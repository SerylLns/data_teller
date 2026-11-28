module DataTeller
  # The palette's endpoint. Answers an HTML fragment (ADR 0002). A refusal is an answer: only a missing user is an HTTP error.
  # There is no per-user limit until T32: every question here is paid to the provider, so do not expose it in production before that.
  class QuestionsController < ApplicationController
    def create
      user = DataTeller.config.current_user_for(request)
      return head(:unauthorized) unless user

      question = params[:data_teller_question]
      outcome = DataTeller.ask(question, user: user)
      I18n.with_locale(DataTeller.config.locale_for(user)) do
        # The question too: a free value in a filter is shown only when the user typed it (ADR 0017 D5).
        view = AnswerView.for(outcome, user: user, question: question.is_a?(String) ? question : nil)
        render partial: "data_teller/questions/outcome", locals: { outcome: outcome, view: view }
      end
    end
  end
end
