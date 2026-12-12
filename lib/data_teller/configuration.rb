require "data_teller/ui_configuration"
require "data_teller/tenant_declaration"

module DataTeller
  # Global settings (config/data_teller.rb). Datasets are declared separately with DataTeller.refine (ADR 0004 D1).
  class Configuration
    ON_INVALID_CONFIG = %i[raise disable].freeze

    MIN_QUERY_TIMEOUT = 0.001

    LIMITS = {
      # Seconds, for a whole question, however many statements it runs (ADR 0013 D2). Postgres reads 0 as "no timeout", which is why
      # zero is refused below.
      query_timeout: 5,
      # Applies to a high-cardinality group_by whose dimension has no max_groups (ADR 0004 D3).
      default_max_groups: 50,
      max_rows: 1_000,
      # Rows on one page of a list (ADR 0016 D4); the next page is asked with a cursor.
      max_list_rows: 50,
      # Beyond this a date series is refused, not cut: a top N of days means nothing.
      max_time_points: 366,
      # Tables joined for one query (ADR 0001 D4).
      max_joins: 5,
      # Up to this many datasets a role's whole catalog goes in the prompt; beyond it a router narrows it first (ADR 0007 D6).
      # An estimate from OpenAI's documented limits, not measured on a large catalog: lower it if a role gets LLM::SchemaTooLarge.
      route_above_datasets: 12
    }.freeze

    # A plain Postgres name: it is quoted in the SQL anyway, and this keeps a typo from becoming a role nobody created.
    DATABASE_ROLE = /\A[a-z_][a-z0-9_]{0,62}\z/

    attr_reader :on_invalid_config, :ui, :roles_resolver, :database_role, :row_security, :llm, :max_query_cost, :currency, *LIMITS.keys

    def initialize
      @on_invalid_config = :raise
      @ui = UiConfiguration.new
      @exposed_models = []
      @tenant = nil
      @roles_resolver = nil
      @current_user_resolver = nil
      @locale_resolver = nil
      @enum_label_resolver = nil
      @llm = nil
      @router_llm = nil
      @authorization = nil
      @database_role = nil
      @row_security = false
      @max_query_cost = nil
      @currency = nil
      LIMITS.each { |name, value| instance_variable_set(:"@#{name}", value) }
    end

    # The Postgres role each query runs as (T37, ADR 0005 D6). nil, the default, keeps the app's own database user.
    def database_role=(value)
      unless value.nil? || (value.is_a?(String) && DATABASE_ROLE.match?(value))
        raise ConfigurationError, "database_role must be a lowercase Postgres role name such as \"data_teller_reader\", or nil, got #{value.inspect}"
      end

      @database_role = value&.dup&.freeze
    end

    # The provider adapter (ADR 0008 D1): anything answering complete and provider_schema, so an integrator can write their own.
    def llm=(adapter)
      @llm = checked_adapter(:llm, adapter)
    end

    # The router's call (ADR 0007 D1) may use a smaller, cheaper model; the same adapter as llm unless set.
    def router_llm=(adapter)
      @router_llm = checked_adapter(:router_llm, adapter)
    end

    def router_llm
      @router_llm || @llm
    end

    # Postgres row-level security on top of the compiler's tenant filter (T39, ADR 0005 D7). Needs database_role, which the
    # policies apply to: the boot refuses one without the other.
    CURRENCY = /\A[A-Z]{3}\z/
    # Examples shown when the palette opens (ADR 0018 D2): few enough to read at a glance, short enough to fit on a line.
    EXAMPLES = 5
    EXAMPLE_LENGTH = 120

    # c.currency = "EUR" — the currency of every tenant's amounts, unless the tenant block says it per tenant (ADR 0017 D4).
    def currency=(value)
      raise ConfigurationError, "currency must be an ISO 4217 code such as \"EUR\", or nil, got #{value.inspect}" unless value.nil? || (value.is_a?(String) && CURRENCY.match?(value))

      @currency = value&.dup&.freeze
    end

    # The tenant's currency, else c.currency. nil, and the amount is shown without one, when the code does not look like one: it is
    # read from the database and shown to the user.
    def currency_for(tenant)
      resolver = @tenant&.currency_resolver
      return @currency unless resolver

      code = resolver.call(tenant)
      code if code.is_a?(String) && CURRENCY.match?(code)
    rescue StandardError => e
      Rails.logger&.error("[DataTeller] tenant currency failed, showing amounts without one: #{e.class}")
      nil
    end

    def row_security=(value)
      raise ConfigurationError, "row_security must be true or false, got #{value.inspect}" unless [ true, false ].include?(value)

      @row_security = value
    end

    # A typo here must never mean "no limit".
    def query_timeout=(value)
      # Below a millisecond it would round to 0, which Postgres reads as no timeout.
      unless value.is_a?(Numeric) && value.real? && value.finite? && value >= MIN_QUERY_TIMEOUT
        raise ConfigurationError, "query_timeout must be a number of seconds, of at least #{MIN_QUERY_TIMEOUT}, got #{value.inspect}"
      end

      @query_timeout = value
    end

    # In the planner's units, not seconds (ADR 0013 D3): they depend on the database's statistics and settings, so there is no default.
    # nil, off, sends no EXPLAIN at all.
    def max_query_cost=(value)
      unless value.nil? || (value.is_a?(Numeric) && value.real? && value.finite? && value.positive?)
        raise ConfigurationError, "max_query_cost must be a positive number, in the planner's cost units, or nil to turn it off, got #{value.inspect}"
      end

      @max_query_cost = value
    end

    LIMITS.keys.without(:query_timeout).each do |name|
      define_method(:"#{name}=") do |value|
        # 0 is a real setting for these two: no join allowed, the router on every question.
        minimum = %i[max_joins route_above_datasets].include?(name) ? 0 : 1
        unless value.is_a?(Integer) && value >= minimum
          raise ConfigurationError, "#{name} must be an Integer of at least #{minimum}, got #{value.inspect}"
        end

        instance_variable_set(:"@#{name}", value)
      end
    end

    # The published configuration holds the tenant resolver: nothing may swap it once it has been validated.
    def freeze
      @ui.freeze
      @exposed_models.freeze
      @tenant&.freeze
      super
    end

    # Both modes fail closed (ADR 0004 D6); the choice is about the host app's availability.
    def on_invalid_config=(value)
      unless ON_INVALID_CONFIG.include?(value)
        raise ConfigurationError, "on_invalid_config must be one of #{ON_INVALID_CONFIG.inspect}, got #{value.inspect}"
      end

      @on_invalid_config = value
    end

    # Required, with its two lines (ADR 0004 D7); boot validation refuses to start without them.
    #   c.tenant do
    #     model Account
    #     resolve { |user| user.account }
    #   end
    def tenant(&block)
      raise ConfigurationError, "tenant needs a block: c.tenant do model Account; resolve { |user| user.account } end" unless block

      @tenant = TenantDeclaration.new.tap { |declaration| declaration.instance_eval(&block) }
    end

    def tenant_declared?
      !@tenant.nil?
    end

    def tenant_model_name
      @tenant&.model_name
    end

    def tenant_resolver
      @tenant&.resolver
    end

    # c.roles { |user| user.roles } — resolved on every request, never cached per user (ADR 0004 D5).
    def roles(&block)
      raise ConfigurationError, "roles needs a block: c.roles { |user| user.roles }" unless block

      @roles_resolver = block
    end

    # c.current_user { |request| request.env["warden"]&.user } — who is asking, for the endpoint and the helper (ADR 0010 D2).
    def current_user(&block)
      raise ConfigurationError, "current_user needs a block: c.current_user { |request| ... }" unless block

      @current_user_resolver = block
    end

    # c.locale { |user| user.locale } — the language of the palette and its answers. The endpoint runs none of the host's filters
    # (ADR 0010 D2), so a locale set in a before_action does not reach it. Without this, the app's default locale.
    def locale(&block)
      raise ConfigurationError, "locale needs a block: c.locale { |user| user.locale }" unless block

      @locale_resolver = block
    end

    # c.examples { |user| [ "How many orders this month?" ] } — questions the palette offers when it opens, written by the host in its
    # users' words (ADR 0018 D2). A click asks one, as that user. Optional: without it the palette opens empty.
    def examples(&block)
      raise ConfigurationError, "examples needs a block: c.examples { |user| [ \"How many orders this month?\" ] }" unless block

      @examples_resolver = block
    end

    # c.enum_label { |model, column, value| model.human_enum(column, value) } — the host's own way to label an enum value, for a host
    # whose convention is not the one Rails reads (ADR 0017 D2). Optional.
    def enum_label(&block)
      raise ConfigurationError, "enum_label needs a block: c.enum_label { |model, column, value| ... }" unless block

      @enum_label_resolver = block
    end

    # c.authorization :pundit — the adapter itself is validated by the authorization ticket (T33).
    def authorization(adapter = nil)
      @authorization = adapter unless adapter.nil?
      @authorization
    end

    # Models are kept by name so that code reloading in development never leaves stale classes in the config.
    def expose(*models)
      @exposed_models |= models.flatten.map { |model| model.respond_to?(:name) ? model.name : model.to_s }
    end

    def exposed_models
      @exposed_models.dup.freeze
    end

    # Fails closed: nil means no tenant, which the compiler turns into a refusal. A resolver returning some other record
    # would otherwise scope every query to the wrong thing. Only the class is logged, a message could hold user data.
    def tenant_for(user)
      return nil unless tenant_resolver && tenant_model_name

      tenant = tenant_resolver.call(user)
      return tenant if tenant.is_a?(tenant_model_name.constantize)

      Rails.logger&.error("[DataTeller] tenant resolver returned #{tenant.class}, expected #{tenant_model_name}") unless tenant.nil?
      nil
    rescue StandardError => e
      Rails.logger&.error("[DataTeller] tenant resolver failed, treating as no tenant: #{e.class}")
      nil
    end

    # Fails closed: no resolver, nil or an error all mean nobody, which the endpoint answers with a 401.
    def current_user_for(request)
      @current_user_resolver&.call(request)
    rescue StandardError => e
      Rails.logger&.error("[DataTeller] current_user failed, treating as nobody: #{e.class}")
      nil
    end

    # nil when the host has no hook or its hook gives nothing usable. Its errors are logged and never break an answer: the label falls back.
    def enum_label_for(model, column, value)
      @enum_label_resolver&.call(model, column, value)
    rescue StandardError => e
      Rails.logger&.error("[DataTeller] enum_label failed for #{model.name}##{column}, using the next label: #{e.class}")
      nil
    end

    # nil means the app's default. So does a locale the gem has no sentences for: the user would read raw translation errors.
    # At most five, each a question the endpoint would take: anything else the block returns is left out.
    def examples_for(user)
      Array(@examples_resolver&.call(user)).select { |example| example.is_a?(String) && example.strip.length.between?(1, EXAMPLE_LENGTH) }
                                           .map(&:strip).uniq.first(EXAMPLES)
    rescue StandardError => e
      Rails.logger&.error("[DataTeller] examples failed, showing none: #{e.class}")
      []
    end

    def locale_for(user)
      locale = @locale_resolver&.call(user).presence
      return nil unless locale && I18n.available_locales.map(&:to_s).include?(locale.to_s)

      locale.to_sym if I18n.exists?("data_teller.palette.trigger", locale.to_sym)
    rescue StandardError => e
      Rails.logger&.error("[DataTeller] locale failed, using the default: #{e.class}")
      nil
    end

    # nil when the tenant's zone is wrong or unknown: the caller refuses, because the wrong "today" is a wrong answer.
    def time_zone_for(tenant)
      resolver = @tenant&.time_zone_resolver
      return Time.zone || ActiveSupport::TimeZone["UTC"] unless resolver

      name = resolver.call(tenant)
      ActiveSupport::TimeZone[name.to_s].tap do |zone|
        Rails.logger&.error("[DataTeller] unknown tenant time zone, refusing the query") unless zone
      end
    rescue StandardError => e
      Rails.logger&.error("[DataTeller] tenant time zone failed, refusing the query: #{e.class}")
      nil
    end

    # Fails closed: no resolver, nil, or an error all mean "no role", which means no access.
    def roles_for(user)
      return [] unless @roles_resolver

      Array(@roles_resolver.call(user)).compact.map(&:to_sym).uniq
    rescue StandardError => e
      Rails.logger&.error("[DataTeller] roles resolver failed, treating as no role: #{e.class}")
      []
    end

    private

    def checked_adapter(name, adapter)
      return adapter if adapter.nil? || LLM.adapter?(adapter)

      raise ConfigurationError, "#{name} must answer complete(system:, user:, schema:) and provider_schema(schema), got #{adapter.class}"
    end
  end
end
