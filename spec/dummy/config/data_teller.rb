DataTeller.configure do |c|
  c.tenant do
    model Account
    resolve { |user| user.account }
    time_zone { |account| account.time_zone }
  end
  c.roles { |user| user.roles }
  # FAKE authentication, for this dummy app only: see DummySessionsController. A real app reads its own session here.
  c.current_user { |request| User.find_by(id: request.session[:dummy_user_id]) }
  # DUMMY_LOCALE=fr bin/rails server, to try the palette in French: the dummy's users have no language of their own.
  c.locale { |_user| ENV["DUMMY_LOCALE"] }
  # FAKE examples, for this dummy app's fake data.
  c.examples { |_user| [ "How many orders this month?", "Revenue by channel this year", "Show me the orders shipping tomorrow" ] }
  c.expose Order, Customer, Product, LineItem, Shipment, Refund, Coupon, Subscription, Invoice, SupportTicket, Review

  # Real eval runs only (ADR 0008 D2): the key comes from the shell, never from a file in the repo, and the CI has none. Never in the test
  # environment: a key left in the shell would turn any spec that does not stub the LLM into a paid call.
  if ENV["OPENAI_API_KEY"].present? && !Rails.env.test?
    c.llm = DataTeller::Providers::OpenAI.new(api_key: ENV["OPENAI_API_KEY"], model: ENV.fetch("OPENAI_MODEL", "gpt-6-luna"))
  end
end
