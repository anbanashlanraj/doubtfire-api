require 'test_helper'

class WorkingFilesApiTest < ActiveSupport::TestCase
  include Rack::Test::Methods
  include TestHelpers::AuthHelper
  include TestHelpers::JsonHelper
  include TestHelpers::TestFileHelper

  CODE_FILE = 'test_files/submissions/002-code.cs'.freeze
  OTHER_CODE_FILE = 'test_files/submissions/MyGame.pas'.freeze
  IMAGE_FILE = 'test_files/submissions/Swinburne.jpg'.freeze
  PDF_FILE = 'test_files/submissions/00_question.pdf'.freeze

  def app
    Rails.application
  end

  def setup
    @unit = FactoryBot.create(:unit, task_count: 0, student_count: 2, unenrolled_student_count: 0,
                                     part_enrolled_student_count: 0, inactive_student_count: 0)
    @task_definition = create_task_definition(@unit, 'WorkingFiles')
    @project = @unit.active_projects.first
  end

  def create_task_definition(unit, abbreviation, group_set: nil)
    TaskDefinition.create!(
      unit_id: unit.id,
      tutorial_stream: unit.tutorial_streams.first,
      abbreviation: abbreviation,
      name: abbreviation,
      description: abbreviation,
      weighting: 4,
      target_grade: 0,
      start_date: Time.zone.now - 1.week,
      target_date: Time.zone.now + 1.week,
      due_date: Time.zone.now + 2.weeks,
      restrict_status_updates: false,
      upload_requirements: [
        { 'key' => 'file0', 'name' => 'Program', 'type' => 'code' },
        { 'key' => 'file1', 'name' => 'Screenshot', 'type' => 'image' },
        { 'key' => 'file2', 'name' => 'Report', 'type' => 'document' }
      ],
      plagiarism_warn_pct: 0.8,
      is_graded: false,
      max_quality_pts: 0,
      group_set: group_set
    )
  end

  def files_url(project = @project, task_definition = @task_definition)
    "/api/projects/#{project.id}/task_def_id/#{task_definition.id}/working_files"
  end

  def put_file(key, path, type, project: @project, task_definition: @task_definition)
    put "#{files_url(project, task_definition)}/#{key}", { file: upload_file(path, type) }
  end

  def task_for(project = @project, task_definition = @task_definition)
    project.task_for_task_definition(task_definition)
  end

  def test_upload_saves_the_file_and_lists_it
    add_auth_header_for(user: @project.student)

    put_file('file0', CODE_FILE, 'text/plain')
    assert_equal 200, last_response.status, last_response_body
    assert_equal 'file0', last_response_body['key']
    assert_equal '002-code.cs', last_response_body['filename']
    assert last_response_body['changed_since_submission']
    assert_equal @project.student.id, last_response_body['uploaded_by']['id']

    working_file = task_for.working_files.find_by(upload_requirement_key: 'file0')
    assert File.exist?(working_file.stored_path)
    assert_equal Digest::SHA256.file(Rails.root.join(CODE_FILE)).hexdigest, working_file.sha256

    get files_url
    assert_equal 200, last_response.status
    assert_equal(['file0'], last_response_body['files'].map { |file| file['key'] })
  end

  def test_replacing_a_file_keeps_one_file_per_requirement
    add_auth_header_for(user: @project.student)

    put_file('file0', CODE_FILE, 'text/plain')
    first_path = task_for.working_files.first.stored_path

    put_file('file0', OTHER_CODE_FILE, 'text/plain')
    assert_equal 200, last_response.status, last_response_body

    working_files = task_for.working_files
    assert_equal 1, working_files.count
    assert_equal 'MyGame.pas', working_files.first.original_filename
    assert File.exist?(working_files.first.stored_path)
    assert_not File.exist?(first_path) unless first_path == working_files.first.stored_path
  end

  def test_images_are_converted_to_jpg_on_upload
    add_auth_header_for(user: @project.student)

    put_file('file1', IMAGE_FILE, 'image/jpeg')
    assert_equal 200, last_response.status, last_response_body
    assert_equal 'image/jpeg', last_response_body['content_type']
    assert_equal 'Swinburne.jpg', last_response_body['filename']

    working_file = task_for.working_files.find_by(upload_requirement_key: 'file1')
    assert working_file.stored_path.end_with?('file1.jpg')
    assert_equal Digest::SHA256.file(working_file.stored_path).hexdigest, working_file.sha256
  end

  def test_rejects_a_file_of_the_wrong_type
    add_auth_header_for(user: @project.student)

    put_file('file2', CODE_FILE, 'text/plain')
    assert_equal 403, last_response.status
    assert_match(/Report/, last_response_body['error'])
    assert_equal 0, task_for.working_files.count
  end

  def test_rejects_an_unknown_upload_requirement
    add_auth_header_for(user: @project.student)

    put_file('file9', CODE_FILE, 'text/plain')
    assert_equal 403, last_response.status
    assert_match(/file9/, last_response_body['error'])
  end

  def test_rejects_a_file_over_the_size_limit
    add_auth_header_for(user: @project.student)

    Task.stub(:max_submission_file_size, 10) do
      put_file('file0', CODE_FILE, 'text/plain')
    end

    assert_equal 403, last_response.status
    assert_match(/file limit/, last_response_body['error'])
    assert_equal 0, task_for.working_files.count
  end

  def test_downloads_a_saved_file
    add_auth_header_for(user: @project.student)
    put_file('file2', PDF_FILE, 'application/pdf')

    get "#{files_url}/file2"
    assert_equal 200, last_response.status
    assert_equal File.binread(Rails.root.join(PDF_FILE)), last_response.body
  end

  def test_removes_one_file_or_all_files
    add_auth_header_for(user: @project.student)
    put_file('file0', CODE_FILE, 'text/plain')
    put_file('file2', PDF_FILE, 'application/pdf')
    stored_paths = task_for.working_files.map(&:stored_path)

    delete_json "#{files_url}/file0"
    assert_equal 200, last_response.status
    assert_equal ['file2'], task_for.working_files.pluck(:upload_requirement_key)

    delete_json files_url
    assert_equal 200, last_response.status
    assert_equal 0, task_for.working_files.count
    stored_paths.each { |path| assert_not File.exist?(path) }
  end

  def test_another_student_cannot_upload_or_read
    other_project = @unit.active_projects.second
    add_auth_header_for(user: other_project.student)

    put_file('file0', CODE_FILE, 'text/plain')
    assert_equal 401, last_response.status

    get files_url
    assert_equal 401, last_response.status
  end

  def upload_all_files
    put_file('file0', CODE_FILE, 'text/plain')
    put_file('file1', IMAGE_FILE, 'image/jpeg')
    put_file('file2', PDF_FILE, 'application/pdf')
  end

  # Clear the queued submission, as if it had been processed, so the task can be submitted again.
  def finish_processing(task)
    FileUtils.rm_rf(FileHelper.student_work_dir(:new, task, false))
  end

  def test_submits_the_saved_files
    add_auth_header_for(user: @project.student)
    upload_all_files

    post "#{files_url}/submit", { trigger: 'ready_for_feedback', comment: 'Please check my program' }
    assert_equal 201, last_response.status, last_response_body

    task = task_for.reload
    assert_equal TaskStatus.ready_for_feedback, task.task_status
    assert task.processing_pdf?
    assert(task.working_files.none?(&:changed_since_submission?))
    assert_equal 3, task.working_files.count
  end

  def test_refuses_to_submit_with_files_missing
    add_auth_header_for(user: @project.student)
    put_file('file0', CODE_FILE, 'text/plain')

    post "#{files_url}/submit", { trigger: 'ready_for_feedback' }
    assert_equal 422, last_response.status
    assert_equal 'Upload Screenshot and Report before submitting this task.', last_response_body['error']
    assert_not task_for.processing_pdf?
  end

  def test_fix_and_resubmit_needs_a_changed_file
    add_auth_header_for(user: @project.student)
    upload_all_files
    post "#{files_url}/submit", { trigger: 'ready_for_feedback' }
    assert_equal 201, last_response.status, last_response_body

    task = task_for.reload
    finish_processing(task)
    task.update!(task_status: TaskStatus.fix_and_resubmit)

    post "#{files_url}/submit", { trigger: 'ready_for_feedback' }
    assert_equal 422, last_response.status
    assert_match(/Replace at least one file/, last_response_body['error'])

    put_file('file0', OTHER_CODE_FILE, 'text/plain')
    post "#{files_url}/submit", { trigger: 'ready_for_feedback' }
    assert_equal 201, last_response.status, last_response_body
    assert_equal TaskStatus.ready_for_feedback, task.reload.task_status
  end

  def test_fills_saved_files_from_an_older_submission
    add_auth_header_for(user: @project.student)
    task = task_for
    zip_path = task.zip_file_path_for_done_task
    FileUtils.mkdir_p(File.dirname(zip_path))
    Zip::File.open(zip_path, create: true) do |zip|
      zip.add("#{task.id}/000-code.cs", Rails.root.join(CODE_FILE).to_s)
      zip.add("#{task.id}/001-image.jpg", Rails.root.join(IMAGE_FILE).to_s)
      zip.add("#{task.id}/002-document.pdf", Rails.root.join(PDF_FILE).to_s)
    end

    post "#{files_url}/from_last_submission"
    assert_equal 201, last_response.status, last_response_body
    assert_equal(%w[file0 file1 file2], last_response_body['files'].map { |file| file['key'] })
    assert(last_response_body['files'].none? { |file| file['changed_since_submission'] })
    assert_equal 'Report.pdf', last_response_body['files'].last['filename']

    # Seeding again leaves the saved files alone
    put_file('file0', OTHER_CODE_FILE, 'text/plain')
    post "#{files_url}/from_last_submission"
    assert_equal 'MyGame.pas', task.working_files.find_by(upload_requirement_key: 'file0').original_filename
  end

  def write_last_submission_zip(task, entries)
    zip_path = task.zip_file_path_for_done_task
    FileUtils.mkdir_p(File.dirname(zip_path))
    Zip::File.open(zip_path, create: true) do |zip|
      entries.each { |name, path| zip.add("#{task.id}/#{name}", Rails.root.join(path).to_s) }
    end
  end

  def test_does_not_fill_saved_files_when_the_requirements_changed
    add_auth_header_for(user: @project.student)
    task = task_for
    write_last_submission_zip(task, { '000-code.cs' => CODE_FILE, '001-image.jpg' => IMAGE_FILE })

    post "#{files_url}/from_last_submission"
    assert_equal 201, last_response.status, last_response_body
    assert_empty last_response_body['files']
    assert_equal 0, task.working_files.count
  end

  def test_restores_a_replaced_or_removed_file_from_the_last_submission
    add_auth_header_for(user: @project.student)
    upload_all_files
    post "#{files_url}/submit", { trigger: 'ready_for_feedback' }
    assert_equal 201, last_response.status, last_response_body
    task = task_for.reload
    finish_processing(task)
    submitted_sha = task.working_files.find_by(upload_requirement_key: 'file0').sha256

    # Replace by mistake, then undo
    put_file('file0', OTHER_CODE_FILE, 'text/plain')
    assert last_response_body['changed_since_submission']
    post "#{files_url}/file0/restore"
    assert_equal 201, last_response.status, last_response_body
    assert_not last_response_body['changed_since_submission']
    assert_equal submitted_sha, task.working_files.find_by(upload_requirement_key: 'file0').sha256

    # Remove by mistake: the list still offers the submitted copy, and undo brings it back
    delete_json "#{files_url}/file0"
    get files_url
    assert_not_includes last_response_body['files'].map { |file| file['key'] }, 'file0'
    assert_includes last_response_body['previous_versions'], 'file0'

    post "#{files_url}/file0/restore"
    assert_equal 201, last_response.status, last_response_body
    assert_equal submitted_sha, task.working_files.find_by(upload_requirement_key: 'file0').sha256
  end

  def test_restore_fails_when_nothing_was_submitted
    add_auth_header_for(user: @project.student)

    post "#{files_url}/file0/restore"
    assert_equal 404, last_response.status
    assert_match(/no submitted file/, last_response_body['error'])
  end

  def test_keeps_the_tar_gz_extension_of_archives
    td = TaskDefinition.create!(
      @task_definition.attributes.except('id', 'created_at', 'updated_at').merge(
        'abbreviation' => 'WorkingFilesArchive',
        'name' => 'WorkingFilesArchive',
        'upload_requirements' => [{ 'key' => 'file0', 'name' => 'Code archive', 'type' => 'zip' }]
      )
    )
    archive = Tempfile.new(['code', '.tar.gz'])
    Zlib::GzipWriter.open(archive.path) { |gz| gz.write('not really a tar, but gzip data') }

    add_auth_header_for(user: @project.student)
    put "#{files_url(@project, td)}/file0", { file: Rack::Test::UploadedFile.new(archive.path, 'application/gzip', original_filename: 'code.tar.gz') }
    assert_equal 200, last_response.status, last_response_body

    working_file = task_for(@project, td).working_files.first
    assert working_file.stored_path.end_with?('file0.tar.gz')
  ensure
    archive&.close!
  end

  def test_group_members_share_one_set_of_files
    group_set = GroupSet.create!(name: 'WorkingFilesGroups', unit: @unit)
    group = Group.create!(group_set: group_set, name: 'WorkingFilesGroup', tutorial: @unit.tutorials.first)
    first_member = @unit.active_projects.first
    second_member = @unit.active_projects.second
    group.add_member(first_member)
    group.add_member(second_member)
    group_task_definition = create_task_definition(@unit, 'WorkingFilesGroup', group_set: group_set)

    add_auth_header_for(user: first_member.student)
    put_file('file0', CODE_FILE, 'text/plain', project: first_member, task_definition: group_task_definition)
    assert_equal 200, last_response.status, last_response_body

    add_auth_header_for(user: second_member.student)
    get files_url(second_member, group_task_definition)
    assert_equal 200, last_response.status
    assert_equal(['file0'], last_response_body['files'].map { |file| file['key'] })
    assert_equal first_member.student.id, last_response_body['files'].first['uploaded_by']['id']

    working_file = SubmissionWorkingFile.find_by(task_definition: group_task_definition)
    assert_equal group.id, working_file.group_id
    assert_nil working_file.project_id
  end
end
