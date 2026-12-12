module DataTeller
  # What the palette shows instead of declared names (ADR 0017). Each label is the first that exists, in this locale: the gem's key, an
  # override the host writes under data_teller.datasets; then the host's own ActiveRecord translations; then the name made readable,
  # never the raw identifier. Built per request: the labels are memoised for one locale.
  class Labels
    PATH_SEPARATOR = " › ".freeze

    # Where a label was found, for `rake data_teller:check` to list the names that fall back (ADR 0017 D1).
    Found = Data.define(:text, :source)

    # For `rake data_teller:check` (ADR 0017 D1): per locale, the names shown as made readable because nothing translates them.
    # Warnings only: a readable name is a fine label in English, and a missing label never stops an app.
    def self.missing(registry:, tenant_model_name:, locales: I18n.available_locales)
      locales.flat_map do |locale|
        labels = new(locale: locale, registry: registry, tenant_model_name: tenant_model_name)
        registry.datasets.filter_map do |dataset|
          names = labels.readable_names(dataset)
          "labels (#{locale}): dataset #{dataset.name}: no label for #{names.join(', ')}, shown made readable" if names.any?
        end
      end
    end

    # For `rake data_teller:check`: per locale, the values of one enum that share a label. Two rows of a breakdown would read the
    # same ("Done" twice, for checked_out and completed), each with its own number, and nothing tells them apart.
    def self.shared(registry:, tenant_model_name:, config: DataTeller.config, locales: I18n.available_locales)
      locales.flat_map do |locale|
        labels = new(locale: locale, registry: registry, tenant_model_name: tenant_model_name, config: config)
        registry.datasets.flat_map do |dataset|
          dataset.dimensions.keys.flat_map do |name|
            labels.shared_values(dataset, name).map do |label, values|
              "labels (#{locale}): dataset #{dataset.name}: #{name} shows #{values.join(' and ')} as #{label.inspect}; " \
                "give one its own label under data_teller.datasets.#{dataset.name}.values.#{name}"
            end
          end
        end
      end
    end

    def initialize(locale: I18n.locale, registry: DataTeller.registry, tenant_model_name: DataTeller.config.tenant_model_name,
                   config: DataTeller.config, currency: nil)
      @locale = locale
      @config = config
      @currency = currency
      @registry = registry
      @tenant_model_name = tenant_model_name
      @memo = {}
    end

    def dataset(name) = dataset_found(name).text
    def metric(dataset, name) = metric_found(dataset, name).text
    def segment(dataset, name) = segment_found(dataset, name).text

    # An own dimension (status) or a path (customer.city), each part labelled: "Customer › City".
    def field(dataset, name) = field_found(dataset, name).text

    def dataset_found(name)
      memo(:dataset, name) do
        override("datasets.#{name}.label") ||
          host_model(registered(name)) ||
          readable(name)
      end
    end

    def metric_found(dataset, name)
      memo(:metric, dataset, name) do
        override("datasets.#{dataset}.metrics.#{name}") ||
          (gem_key("metrics.count") if name.to_s == "count") ||
          readable(name)
      end
    end

    def segment_found(dataset, name)
      memo(:segment, dataset, name) { override("datasets.#{dataset}.segments.#{name}") || readable(name) }
    end

    def field_found(dataset, name)
      memo(:field, dataset, name) do
        *steps, dimension = name.to_s.split(".")
        next dimension_found(registered(dataset), dimension) if steps.empty?

        hop = hop_for(registered(dataset), steps)
        next readable(name.to_s.tr(".", " ")) unless hop

        parts = steps.each_with_index.map do |step, index|
          association_found(index.zero? ? registered(dataset) : hop.via[index - 1], step, hop.via[index])
        end
        parts << dimension_found(hop.target, dimension)
        Found.new(text: parts.map(&:text).join(PATH_SEPARATOR), source: parts.map(&:source).include?(:readable) ? :readable : :translated)
      end
    end

    # A value read from the database, in a column of this field: an enum's or a boolean's is labelled (ADR 0017 D2), any other is shown
    # as stored. Enum names are a closed set, so the host's hook never sees a value the user typed.
    def value(dataset, field_name, value)
      return value unless value.is_a?(String) || value == true || value == false
      return gem_key("values.#{value}")&.text || value.to_s if value == true || value == false

      memo(:value, dataset, field_name, value) do
        model, owner, dimension = column_of(dataset, field_name)
        next value unless model&.defined_enums&.key?(dimension.column)

        enum_value(model, owner, dimension, value)
      end
    end

    # A date, a time, or a group's bucket by granularity, in the gem's patterns with the host's month names (ADR 0017 D3). The value is
    # already in the tenant's zone: a list's times are decoded in it, a bucket is computed in it.
    def date(value, granularity = nil)
      return value unless value.is_a?(Date) || value.respond_to?(:strftime)

      granularity = granularity&.to_s
      value = value.to_date if granularity
      kind = granularity || (value.is_a?(Date) ? "date" : "time")
      pattern = gem_key("formats.#{kind}")&.text || gem_key("formats.date")&.text
      localized(value, pattern) || iso(value, kind)
    end

    # A metric's value: money when declared so (ADR 0017 D4), else a number with the locale's delimiters, rounded to 2 decimals.
    def metric_value(dataset, name, value)
      return value unless value.is_a?(Numeric)

      metric = registered(dataset)&.metrics&.[](name.to_sym)
      metric&.money? ? money(value, cents: metric_in_cents?(registered(dataset), metric)) : number(value)
    end

    # A dimension's value: a date by its granularity, an enum or boolean by its label, money when declared so. Any other is shown as
    # stored: a year or an id with a thousands separator would read wrong.
    def field_value(dataset, name, value, granularity = nil)
      return date(value, granularity) if value.is_a?(Date) || value.is_a?(Time) || value.is_a?(ActiveSupport::TimeWithZone)
      return value(dataset, name, value) unless value.is_a?(Numeric)

      _model, _owner, dimension = column_of(dataset, name)
      dimension&.money? ? money(value, cents: dimension.in_cents?) : value
    end

    def money(value, cents:)
      amount = cents ? value.to_d / 100 : value
      return delimited(ActiveSupport::NumberHelper.number_to_rounded(amount, precision: 2, locale: @locale)) unless @currency

      symbol = gem_key("currencies.#{@currency}")&.text
      ActiveSupport::NumberHelper.number_to_currency(amount, unit: symbol || @currency, precision: 2, locale: @locale,
                                                             **(symbol ? {} : { format: "%n %u" }))
    end

    def number(value)
      return delimited(value) if value.is_a?(Integer)

      delimited(ActiveSupport::NumberHelper.number_to_rounded(value, precision: 2, strip_insignificant_zeros: true, locale: @locale))
    end

    # Whether a field is an enum: its values are labelled and a closed set. Reads the model's code, not the database.
    def enum?(dataset, name)
      model, _owner, dimension = column_of(dataset, name)
      !!model&.defined_enums&.key?(dimension.column)
    end

    # Whether the dataset has this field, own or through a path: a clarification option names one without its dataset.
    def field?(dataset, name) = !column_of(dataset, name)[2].nil?

    # The labels several values of an enum share, each with those values.
    def shared_values(dataset, name)
      model, _owner, dimension = column_of(dataset.name, name)
      values = model&.defined_enums&.[](dimension.column)&.keys || []
      values.group_by { |value| value(dataset.name, name, value) }.select { |_label, same| same.size > 1 }
    end

    def readable_names(dataset)
      [
        ("the dataset" if dataset_found(dataset.name).source == :readable),
        *[ :count, *dataset.metrics.keys ].uniq.filter_map { |name| "metric #{name}" if metric_found(dataset.name, name).source == :readable },
        *dataset.dimensions.keys.filter_map { |name| name.to_s if field_found(dataset.name, name).source == :readable },
        *dataset.segments.keys.filter_map { |name| "segment #{name}" if segment_found(dataset.name, name).source == :readable }
      ].compact
    end

    private

    def delimited(value) = ActiveSupport::NumberHelper.number_to_delimited(value, locale: @locale)

    # A ratio is in the unit of its numerator, itself maybe a ratio.
    def metric_in_cents?(dataset, metric, depth = 0)
      return metric.in_cents? unless metric.ratio? && depth < 5

      numerator = dataset.metrics[metric.of.first.to_sym]
      numerator ? metric_in_cents?(dataset, numerator, depth + 1) : false
    end

    ISO = { "time" => "%Y-%m-%d %H:%M", "month" => "%Y-%m", "year" => "%Y" }.freeze
    private_constant :ISO

    # Month names come from the host's locale (rails-i18n or its own files). A locale without them gives "Translation missing", or
    # raises, depending on the host's handler: either way, ISO.
    def localized(value, pattern)
      return unless pattern

      quarter = pattern.gsub("%{quarter}", ((value.month - 1) / 3 + 1).to_s)
      text = I18n.l(value, format: quarter, locale: @locale)
      text if usable?(text)
    rescue I18n::ArgumentError
      nil
    end

    def iso(value, kind)
      return "#{value.year}-Q#{(value.month - 1) / 3 + 1}" if kind == "quarter"

      value.strftime(ISO.fetch(kind, "%Y-%m-%d"))
    end

    # 1. The gem's key, on the dataset that declares the dimension. 2. The host's hook. 3. The form human_attribute_name("status.paid")
    # reads, the model's own key only. 4. The value made readable.
    def enum_value(model, owner, dimension, value)
      gem_key("datasets.#{owner.name}.values.#{dimension.name}.#{value}")&.text ||
        I18n.with_locale(@locale) { @config.enum_label_for(model, dimension.column, value) }.then { |text| text if usable?(text) } ||
        host_enum(model, dimension.column, value) ||
        value.humanize
    end

    def host_enum(model, column, value)
      key = model.lookup_ancestors.map { |ancestor| "activerecord.attributes.#{ancestor.model_name.i18n_key}/#{column}.#{value}" }.find { |candidate| exists?(candidate) }
      return unless key

      text = I18n.t(key, locale: @locale)
      text if usable?(text)
    end

    # The model, the dataset and the dimension a field reads: its own, or the end of its path.
    def column_of(dataset, field_name)
      *steps, name = field_name.to_s.split(".")
      owner = steps.empty? ? registered(dataset) : hop_for(registered(dataset), steps)&.target
      dimension = owner&.dimensions&.[](name.to_sym)
      [ (model_class(owner) if dimension), owner, dimension ]
    end

    def dimension_found(dataset, name)
      declared = dataset&.dimensions&.[](name.to_sym)
      override("datasets.#{dataset&.name}.dimensions.#{name}") ||
        (host_attribute(dataset, declared.column) if declared) ||
        readable(name)
    end

    # The association's own translation, else the name of the model it reaches, singular: "Customer", not "Customers".
    def association_found(dataset, step, target)
      host_attribute(dataset, step) || host_model(target, count: 1) || readable(step)
    end

    def override(key) = gem_key(key)

    # Looked up before it is read: whether I18n.t raises or answers "Translation missing" on a missing key is the host's setting.
    def gem_key(key)
      return unless exists?("data_teller.#{key}")

      text = I18n.t("data_teller.#{key}", locale: @locale)
      Found.new(text: text, source: :override) if usable?(text)
    end

    # model_name.human always answers, with the class name when nothing is translated, so the key is looked up first.
    def host_model(dataset, count: 2)
      klass = model_class(dataset)
      return unless klass && klass.lookup_ancestors.any? { |ancestor| exists?("activerecord.models.#{ancestor.model_name.i18n_key}") }

      text = klass.model_name.human(count: count, locale: @locale)
      Found.new(text: text, source: :host) if usable?(text)
    end

    # The model's own key only: human_attribute_name also reads attributes.<name>, shared by every model, where a word may mean
    # something else.
    def host_attribute(dataset, attribute)
      klass = model_class(dataset)
      return unless klass && klass.lookup_ancestors.any? { |ancestor| exists?("activerecord.attributes.#{ancestor.model_name.i18n_key}.#{attribute}") }

      text = klass.human_attribute_name(attribute, locale: @locale)
      Found.new(text: text, source: :host) if usable?(text)
    end

    def readable(name) = Found.new(text: name.to_s.humanize, source: :readable)

    def exists?(key) = I18n.exists?(key, @locale)

    # A key that holds a tree (`dimensions:` with children) is not a label, nor is the string I18n returns for a missing key.
    def usable?(text) = text.is_a?(String) && !text.strip.empty? && !text.start_with?("Translation missing")

    def registered(name) = @registry.dataset(name.to_sym)

    def model_class(dataset) = dataset && ModelLookup.active_record_class(dataset.model_name)

    def hop_for(dataset, steps)
      return unless dataset

      hops = memo(:hops, dataset.name) do
        DimensionPaths.hops(dataset, registry: @registry, tenant_model_name: @tenant_model_name)
      end
      hops.find { |hop| hop.steps.map(&:to_s) == steps }
    end

    def memo(*key)
      @memo.fetch(key) { @memo[key] = yield }
    end
  end
end
