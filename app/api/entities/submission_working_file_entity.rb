module Entities
  class SubmissionWorkingFileEntity < Grape::Entity
    expose :upload_requirement_key, as: :key
    expose :original_filename, as: :filename
    expose :content_type
    expose :byte_size
    expose :sha256
    expose :previous_sha256
    expose :changed_since_submission?, as: :changed_since_submission
    expose :updated_at, as: :uploaded_at

    expose :uploaded_by do |working_file|
      user = working_file.uploaded_by
      user && { id: user.id, name: user.name }
    end
  end
end
