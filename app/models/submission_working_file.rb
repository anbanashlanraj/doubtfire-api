require 'digest'

# A file a student (or their group, for group tasks) has uploaded for one of a task's
# upload requirements. Files are saved as soon as they are uploaded and stay between
# submissions, so a resubmission starts from the files already there.
#
# The row records the file's details; the file itself is stored on disk in the
# owner's working folder, named after the upload requirement (e.g. file0.jpg).
class SubmissionWorkingFile < ApplicationRecord
  # Raised when an uploaded file can't be accepted, with a message for the student.
  class RejectedFile < StandardError; end

  belongs_to :task_definition, optional: false
  belongs_to :project, optional: true
  belongs_to :group, optional: true
  belongs_to :uploaded_by, class_name: 'User', optional: true

  validates :upload_requirement_key, :original_filename, :byte_size, :sha256, presence: true
  validate :exactly_one_owner

  after_destroy_commit :delete_stored_file

  # Save (or replace) the file for one upload requirement of a task.
  #
  # @param task [Task] the task the file is for; group tasks store it for the group
  # @param key [String] the upload requirement key, e.g. "file0"
  # @param file [Hash] the uploaded file, with :filename and :tempfile
  # @param user [User] who is uploading
  # @return [SubmissionWorkingFile]
  # @raise [RejectedFile] when the requirement doesn't exist or the file isn't acceptable
  def self.store!(task:, key:, file:, user:)
    requirement = task.upload_requirements.find { |req| req['key'] == key }
    raise RejectedFile, "This task has no upload requirement '#{key}'." if requirement.nil?

    kind = requirement['type'] == 'archive' ? 'zip' : requirement['type']
    check_file!(file, requirement['name'], kind)

    task.submission_lock_target.with_lock do
      working_file = task.working_files.find_or_initialize_by(upload_requirement_key: key)
      working_file.assign_attributes(owner_attributes(task))
      working_file.save_upload!(file, kind, user)
      working_file
    end
  end

  def self.check_file!(file, name, kind)
    result = FileHelper.accept_file(file, name, kind)
    raise RejectedFile, "'#{name}' is invalid: #{result[:msg]}" unless result[:accepted]

    max_size = Task.max_submission_file_size
    return if File.size(file['tempfile'].path) <= max_size

    raise RejectedFile, "'#{name}' exceeds the #{max_size / 1_000_000}MB file limit. Try compressing or reformat and upload it again."
  end

  def self.owner_attributes(task)
    if task.group_task?
      { group: task.group, project: nil }
    else
      { project: task.project, group: nil }
    end
  end

  # The folder holding this owner's working files for the task definition. It is built from
  # ids only, so the file can still be found while its project or task definition is deleted.
  def folder
    owner = group_id ? "group-#{group_id}" : "project-#{project_id}"
    File.join(
      Doubtfire::Application.config.student_work_dir,
      'working',
      FileHelper.sanitized_path(owner, task_definition_id.to_s)
    )
  end

  # The stored file on disk, or nil if it is missing.
  def stored_path
    stored_files.first
  end

  # True when the file differs from the one in the last submission (or there was none).
  def changed_since_submission?
    previous_sha256.nil? || sha256 != previous_sha256
  end

  # Copy the upload into place, converting images to JPG, then record its details.
  # The new file is prepared first, so a failed upload leaves the previous file in place.
  def save_upload!(file, kind, user)
    FileUtils.mkdir_p(folder)
    extension = kind == 'image' ? '.jpg' : File.extname(file[:filename].to_s).downcase
    prepared = File.join(folder, ".uploading-#{upload_requirement_key}#{extension}")

    begin
      prepare_file(file['tempfile'].path, prepared, kind)

      delete_stored_file
      destination = File.join(folder, "#{upload_requirement_key}#{extension}")
      FileUtils.mv(prepared, destination)
    ensure
      FileUtils.rm_f(prepared)
    end

    self.original_filename = file[:filename].to_s
    self.content_type = kind == 'image' ? 'image/jpeg' : (file[:type].presence || 'application/octet-stream')
    self.byte_size = File.size(destination)
    self.sha256 = Digest::SHA256.file(destination).hexdigest
    self.uploaded_by = user
    save!
  end

  private

  def prepare_file(source, prepared, kind)
    if kind == 'image'
      return if FileHelper.compress_image_to_dest(source, prepared, true)

      raise RejectedFile, 'The image could not be processed. Export it as a smaller JPEG or PNG and upload it again.'
    end

    FileUtils.cp(source, prepared)
  end

  def stored_files
    Dir.glob(File.join(folder, "#{upload_requirement_key}.*"))
  end

  def delete_stored_file
    FileUtils.rm_f(stored_files)
  end

  def exactly_one_owner
    return if project_id.present? ^ group_id.present?

    errors.add(:base, 'A working file must belong to either a project or a group')
  end
end
