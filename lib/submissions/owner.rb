# frozen_string_literal: true

module Submissions
  # BOB Pro: whose document this is. The person who sent it; when nobody is recorded, the template's author, but only
  # for one started from the template's public link. Anything else has no owner and only Admins can see it.
  module Owner
    module_function

    def call(submission)
      return submission.created_by_user if submission.created_by_user_id?

      submission.template&.author if submission.source_link?
    end

    # The same person's id, without loading them: lists check it once per row.
    def id_for(submission)
      return submission.created_by_user_id if submission.created_by_user_id?

      submission.template&.author_id if submission.source_link?
    end

    # Same rule as .call, as a query. A single condition on submissions, so it joins with nothing.
    def scope(user)
      submissions = Submission.where(account_id: user.account_id)

      submissions.where(created_by_user_id: user.id).or(
        submissions.where(created_by_user_id: nil, source: 'link',
                          template_id: Template.where(author_id: user.id).select(:id))
      )
    end
  end
end
