module Submission
  #
  # Checks shared by the endpoints that accept files towards a submission:
  # the all-at-once submission upload and the per-file working files.
  #
  module SubmissionUploadHelpers
    #
    # Find the task for the request's project and task definition, stopping the request
    # with an error if the current user can't upload files for it.
    #
    def task_open_for_upload!
      project = Project.find(params[:id])
      task_definition = project.unit.task_definitions.find(params[:task_definition_id])

      # check the user can put this task
      unless authorise? current_user, project, :make_submission
        error!({ error: "Not authorised to submit task '#{task_definition.name}'" }, 401)
      end

      if task_definition.staff_managed_task && !authorise?(current_user, project, :assess)
        error!({ error: 'Only teaching staff can upload a submission for this task.' }, 403)
      end

      task = project.task_for_task_definition(task_definition)

      # Check if user is allowed to submit
      if !authorise?(current_user, project, :assess) && (opening_error = task.submission_not_open_error)
        error!({ error: opening_error }, 403)
      end

      if task.group_task? && !task.group
        error!({ error: "This task requires a group submission. Ensure you are in a group for the unit's #{task_definition.group_set.name}" }, 403)
      end

      if (prerequisite_error = task.unmet_prerequisite_error)
        error!({ error: prerequisite_error }, 409)
      end

      task
    end
  end
end
