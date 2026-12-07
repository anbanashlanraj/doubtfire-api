require 'grape'

module Submission
  # Files saved one at a time towards a task's submission. Each file is checked and
  # stored as soon as it is uploaded, and the files stay between submissions.
  class WorkingFilesApi < Grape::API
    helpers SubmissionUploadHelpers
    helpers AuthenticationHelpers
    helpers AuthorisationHelpers
    helpers FileStreamHelper

    before do
      authenticated?
    end

    helpers do
      # The task for the request, when the current user may read its submission files.
      def task_for_reading
        project = Project.find(params[:id])
        task_definition = project.unit.task_definitions.find(params[:task_definition_id])

        unless authorise? current_user, project, :get_submission
          error!({ error: "Not authorised to get task '#{task_definition.name}'" }, 401)
        end

        project.task_for_task_definition(task_definition)
      end

      def working_file_for(task, key)
        working_file = task.working_files.find_by(upload_requirement_key: key)
        error!({ error: "No file has been uploaded for '#{key}'" }, 404) if working_file.nil?
        working_file
      end
    end

    desc 'List the files saved so far towards the task\'s submission'
    get '/projects/:id/task_def_id/:task_definition_id/working_files' do
      task = task_for_reading
      present task.working_files.includes(:uploaded_by).order(:upload_requirement_key), with: Entities::SubmissionWorkingFileEntity
    end

    desc 'Download one saved file'
    params do
      requires :key, type: String, desc: 'The upload requirement key, e.g. file0'
    end
    get '/projects/:id/task_def_id/:task_definition_id/working_files/:key' do
      task = task_for_reading
      working_file = working_file_for(task, params[:key])

      path = working_file.stored_path
      error!({ error: "The file for '#{params[:key]}' could not be found" }, 404) if path.nil?

      content_type working_file.content_type.presence || 'application/octet-stream'
      header['Content-Disposition'] = "attachment; filename=#{working_file.original_filename}"
      stream_file path
    end

    desc 'Upload or replace the file for one upload requirement'
    params do
      requires :key, type: String, desc: 'The upload requirement key, e.g. file0'
      requires :file, type: File, desc: 'The file to save'
    end
    put '/projects/:id/task_def_id/:task_definition_id/working_files/:key' do
      task = task_open_for_upload!

      begin
        working_file = SubmissionWorkingFile.store!(task: task, key: params[:key], file: params[:file], user: current_user)
      rescue SubmissionWorkingFile::RejectedFile => e
        error!({ error: e.message }, 403)
      end

      present working_file, with: Entities::SubmissionWorkingFileEntity
    end

    desc 'Remove the file for one upload requirement'
    params do
      requires :key, type: String, desc: 'The upload requirement key, e.g. file0'
    end
    delete '/projects/:id/task_def_id/:task_definition_id/working_files/:key' do
      task = task_open_for_upload!
      task.submission_lock_target.with_lock do
        working_file_for(task, params[:key]).destroy!
      end

      present :result, 'removed', with: Grape::Presenters::Presenter
    end

    desc 'Remove all the saved files'
    delete '/projects/:id/task_def_id/:task_definition_id/working_files' do
      task = task_open_for_upload!
      task.submission_lock_target.with_lock do
        task.working_files.destroy_all
      end

      present :result, 'removed', with: Grape::Presenters::Presenter
    end
  end
end
