# frozen_string_literal: true

module Abilities
  # BOB Pro: what a person with the Member role reaches. Each pair is one rule, as a query and as a check on one record.
  module MemberConditions
    module_function

    def readable_templates(user)
      templates = Template.where(account_id: user.account_id)

      templates.where(author_id: user.id).or(templates.where(shared_with_team: true))
    end

    def readable_template?(template, user)
      template.account_id == user.account_id && (template.author_id == user.id || template.shared_with_team?)
    end

    def editable_templates(user)
      Template.where(account_id: user.account_id, author_id: user.id, shared_with_team: false)
    end

    def editable_template?(template, user)
      template.account_id == user.account_id && template.author_id == user.id && !template.shared_with_team?
    end

    # A template being made has no account or author yet when it is first checked.
    def creatable_template?(template, user)
      template.new_record? && !template.shared_with_team? &&
        [nil, user.account_id].include?(template.account_id) && [nil, user.id].include?(template.author_id)
    end

    def owned_submission?(submission, user)
      submission.account_id == user.account_id && Submissions::Owner.id_for(submission) == user.id
    end

    def owned_submitters(user)
      Submitter.where(submission_id: Submissions::Owner.scope(user).select(:id))
    end

    # Folders holding a template this person can read, and the folder above such a folder.
    def visible_folders(user)
      folders = TemplateFolder.where(account_id: user.account_id)
      holding = folders.where(id: readable_templates(user).select(:folder_id))

      holding.or(folders.where(id: holding.select(:parent_folder_id)))
    end
  end
end
