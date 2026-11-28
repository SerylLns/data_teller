module DataTeller
  # What the palette shows for an outcome (ADR 0017 D5): headers, cells, the line saying what was understood, clarification options.
  # Every string comes from the labels, the database or the user's own question. The model's strings are compared, never shown
  # (ADR 0001 D5).
  class AnswerView
    Column = Data.define(:header, :format)

    # In the request's locale, so build it inside I18n.with_locale.
    def self.for(outcome, user:, question: nil)
      tenant = DataTeller.config.tenant_for(user)
      labels = Labels.new(locale: I18n.locale, currency: (DataTeller.config.currency_for(tenant) if tenant))
      new(outcome, labels: labels, question: question)
    end

    def initialize(outcome, labels:, question: nil, registry: DataTeller.registry)
      @outcome = outcome
      @labels = labels
      @question = question.to_s
      @registry = registry
      @query = outcome.query.is_a?(Hash) ? outcome.query : {}
      @dataset = @query["dataset"]
    end

    def headers = columns.map(&:header)

    def rows
      @outcome.result.rows.map do |row|
        row.each_with_index.map { |value, index| columns[index] ? columns[index].format.call(value) : value }
      end
    end

    # "Orders · Count · paid · City = Lyon", the period apart: the view shows it after.
    def understood
      [ @labels.dataset(@dataset), list? ? I18n.t("data_teller.outcome.list") : @labels.metric(@dataset, @query["metric"]),
        *Array(@query["filters"]).map { |filter| filter_text(filter) } ]
    end

    def period
      range = @outcome.result&.period
      return unless range

      last = range.last.is_a?(Date) ? range.last - 1 : range.last
      "#{@labels.date(range.first)} → #{@labels.date(last)}"
    end

    def clarify_options = Array(@query.dig("clarify", "options")).map { |option| option_label(option.to_s) }

    private

    def list? = @query["list"] == true

    def columns
      @columns ||= @outcome.result.columns.each_with_index.map { |name, index| list? ? field_column(name) : aggregate_column(name, index) }
    end

    def field_column(name, granularity = nil)
      Column.new(header: @labels.field(@dataset, name), format: ->(value) { @labels.field_value(@dataset, name, value, granularity) })
    end

    def metric_column(name, header = @labels.metric(@dataset, name))
      Column.new(header: header, format: ->(value) { @labels.metric_value(@dataset, name, value) })
    end

    # The columns are the groups in the query's order, then the metric, then for a compare its previous value (Compiler, ComparedPlan).
    def aggregate_column(name, index)
      group = Array(@query["group_by"])[index]
      metric = @query["metric"].to_s
      return field_column(name, group["granularity"]) if group.is_a?(Hash) && group["dimension"] == name
      return metric_column(metric) if name == metric
      return metric_column(metric, I18n.t("data_teller.outcome.previous", metric: @labels.metric(@dataset, metric))) if name == "previous_#{metric}"

      Column.new(header: name.to_s.humanize, format: ->(value) { value })
    end

    def filter_text(filter)
      return @labels.segment(@dataset, filter["segment"]) if filter["segment"]

      name = filter["dimension"]
      field = @labels.field(@dataset, name)
      op = filter["op"].to_s
      return I18n.t("data_teller.outcome.filter.#{op}", field: field) if %w[is_null is_not_null].include?(op)

      values = Array(filter["value"]).map { |value| shown_value(name, value) }
      return I18n.t("data_teller.outcome.filter.hidden", field: field) if values.empty? || values.any?(&:nil?)

      I18n.t("data_teller.outcome.filter.#{op}", field: field, value: values.join(", "), default: I18n.t("data_teller.outcome.filter.hidden", field: field))
    end

    # A value that cannot carry the model's text is shown: an enum's label, a boolean, a number. A free one only when the user typed it,
    # case aside: then it is the user's text shown back. nil means "filtered", with no value.
    def shown_value(name, value)
      case value
      when true, false, Numeric then @labels.field_value(@dataset, name, value).to_s
      when String
        return @labels.value(@dataset, name, value) if @labels.enum?(@dataset, name)

        value if !value.strip.empty? && @question.downcase.include?(value.downcase)
      end
    end

    # An option is a name the validator checked against the catalog: a dataset, or a metric, field or segment of one. The dataset of the
    # question comes first, as the most likely owner.
    def option_label(name)
      return @labels.dataset(name) if @registry.dataset(name)

      owners = [ @registry.dataset(@dataset.to_s), *@registry.datasets ].compact.uniq
      if (owner = owners.find { |dataset| dataset.metrics.key?(name.to_sym) || name == "count" })
        @labels.metric(owner.name, name)
      elsif (owner = owners.find { |dataset| dataset.segments.key?(name.to_sym) })
        @labels.segment(owner.name, name)
      elsif (owner = owners.find { |dataset| @labels.field?(dataset.name, name) })
        @labels.field(owner.name, name)
      else
        name.humanize
      end
    end
  end
end
