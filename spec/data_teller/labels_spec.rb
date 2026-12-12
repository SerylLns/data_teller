require "rails_helper"

# ADR 0017 D1: the gem's key, then the host's ActiveRecord translations, then the name made readable. Never the raw identifier.
RSpec.describe DataTeller::Labels do
  subject(:labels) { described_class.new(locale: :fr) }

  around do |example|
    example.run
  ensure
    I18n.backend.reload!
  end

  # Loaded first: the backend reads its files on the first lookup, and would write them over what a test stored before.
  def translate(locale = :fr, tree)
    I18n.backend.send(:init_translations) unless I18n.backend.initialized?
    I18n.backend.store_translations(locale, tree)
  end

  context "when nobody translated anything" do
    it "makes every name readable" do
      expect(labels.dataset(:orders)).to eq("Orders")
      expect(labels.field(:orders, :ordered_at)).to eq("Ordered at")
      expect(labels.metric(:orders, :avg_basket)).to eq("Avg basket")
      expect(labels.segment(:orders, :with_coupon)).to eq("With coupon")
      expect(labels.field(:orders, "customer.city")).to eq("Customer › City")
    end

    it "translates count, the metric every dataset has" do
      expect(labels.metric(:orders, :count)).to eq("Nombre")
      expect(described_class.new(locale: :en).metric(:orders, :count)).to eq("Count")
    end
  end

  context "when the host translates its models" do
    before do
      translate(activerecord: {
        models: { order: { one: "Commande", other: "Commandes" }, customer: "Client" },
        attributes: { order: { ordered_at: "Date de commande", status: "Statut" }, customer: { city: "Ville" } }
      })
    end

    it "uses the host's words, the dataset in the plural" do
      expect(labels.dataset(:orders)).to eq("Commandes")
      expect(labels.dataset(:customers)).to eq("Client")
      expect(labels.field(:orders, :ordered_at)).to eq("Date de commande")
    end

    it "labels a path by the model it reaches when the association has no translation of its own" do
      expect(labels.field(:orders, "customer.city")).to eq("Client › Ville")
    end

    it "labels a path by the association when the host translated it" do
      translate(activerecord: { attributes: { order: { customer: "Acheteur" } } })

      expect(labels.field(:orders, "customer.city")).to eq("Acheteur › Ville")
    end

    it "lets the gem's key override the host's, for a label written for a form" do
      translate(data_teller: { datasets: { orders: { label: "Ventes", dimensions: { ordered_at: "Commandée le" },
                                                     metrics: { count: "Ventes", revenue: "CA" }, segments: { paid: "payées" } } } })

      expect(labels.dataset(:orders)).to eq("Ventes")
      expect(labels.field(:orders, :ordered_at)).to eq("Commandée le")
      expect(labels.metric(:orders, :count)).to eq("Ventes")
      expect(labels.metric(:orders, :revenue)).to eq("CA")
      expect(labels.segment(:orders, :paid)).to eq("payées")
    end
  end

  it "ignores a translation shared by every model, where a word may mean something else" do
    translate(attributes: { status: "État civil" }, activerecord: { attributes: { status: "État civil" } })

    expect(labels.field(:orders, :status)).to eq("Status")
  end

  it "ignores a key that holds a tree, or is empty" do
    translate(data_teller: { datasets: { orders: { label: { nested: "x" }, metrics: { revenue: " " } } } })

    expect(labels.dataset(:orders)).to eq("Orders")
    expect(labels.metric(:orders, :revenue)).to eq("Revenue")
  end

  it "says where each label came from, for rake data_teller:check" do
    translate(activerecord: { models: { order: "Commande" } })

    expect(labels.dataset_found(:orders).source).to eq(:host)
    expect(labels.field_found(:orders, :ordered_at).source).to eq(:readable)
    expect(labels.metric_found(:orders, :count).source).to eq(:override)
  end

  # ADR 0017 D2: the gem's key, the host's hook, the form Rails reads, the value made readable.
  describe "values" do
    it "labels an enum value, own or through a path, and leaves any other value as stored" do
      expect(labels.value(:orders, :status, "paid")).to eq("Paid")
      expect(labels.value(:orders, :channel, "web")).to eq("Web")
      expect(labels.value(:orders, "customer.city", "lyon")).to eq("lyon")
      expect(labels.value(:orders, :total_cents, 1200)).to eq(1200)
      expect(labels.value(:orders, :status, nil)).to be_nil
      expect(labels.value(:orders, :status, true)).to eq("Oui")
    end

    it "reads the form human_attribute_name reads, the model's own key only" do
      translate(activerecord: { attributes: { "order/status": { paid: "Payée" }, status: { shipped: "Expédiée" } } })

      expect(labels.value(:orders, :status, "paid")).to eq("Payée")
      expect(labels.value(:orders, :status, "shipped")).to eq("Shipped")
    end

    context "with the host's hook" do
      let(:config) { DataTeller.config.dup }

      subject(:labels) { described_class.new(locale: :fr, config: config) }

      it "uses it before the form Rails reads, after the gem's key" do
        config.enum_label { |model, column, value| "#{model.name}.#{column}.#{value} en #{I18n.locale}" }
        translate(activerecord: { attributes: { "order/status": { paid: "Payée" } } })
        translate(data_teller: { datasets: { orders: { values: { status: { cancelled: "Annulée" } } } } })

        expect(labels.value(:orders, :status, "paid")).to eq("Order.status.paid en fr")
        expect(labels.value(:orders, :status, "cancelled")).to eq("Annulée")
      end

      it "moves on when it fails, gives nothing, or gives the string of a missing translation" do
        allow(Rails.logger).to receive(:error)
        translate(activerecord: { attributes: { "order/status": { paid: "Payée" } } })

        [ -> { raise "boom" }, -> { nil }, -> { 42 }, -> { "  " }, -> { I18n.t("activerecord.enums.order.status.paid") } ].each do |hook|
          config.enum_label { |*| hook.call }
          expect(described_class.new(locale: :fr, config: config).value(:orders, :status, "paid")).to eq("Payée")
        end
        expect(Rails.logger).to have_received(:error).with(/enum_label failed for Order#status.*RuntimeError/)
      end
    end
  end

  # ADR 0017 D3: the gem's patterns, the host's month names, ISO in a locale that has none.
  describe "dates" do
    let(:day) { Date.new(2026, 11, 28) }
    let(:moment) { Time.utc(2026, 11, 28, 14, 5).in_time_zone("Europe/Paris") }

    it "uses the locale's month names" do
      english = described_class.new(locale: :en)

      expect(english.date(day)).to eq("28 Nov 2026")
      expect(english.date(moment)).to eq("28 Nov 2026 15:05")
      expect(english.date(Time.utc(2026, 11, 1), :month)).to eq("November 2026")
      expect(english.date(Time.utc(2026, 11, 23), "week")).to eq("week of 23 Nov 2026")
      expect(english.date(Time.utc(2026, 10, 1), "quarter")).to eq("Q4 2026")
      expect(english.date(Time.utc(2026, 1, 1), "year")).to eq("2026")
      expect(english.date(Time.utc(2026, 11, 28), "day")).to eq("28 Nov 2026")
    end

    it "uses the host's month names in its language" do
      translate(date: { month_names: [ nil, *%w[janvier février mars avril mai juin juillet août septembre octobre novembre décembre] ],
                        abbr_month_names: [ nil, *%w[janv. févr. mars avr. mai juin juil. août sept. oct. nov. déc.] ] })

      expect(labels.date(day)).to eq("28 nov. 2026")
      expect(labels.date(Time.utc(2026, 11, 1), :month)).to eq("novembre 2026")
      expect(labels.date(Time.utc(2026, 10, 1), :quarter)).to eq("T4 2026")
      expect(labels.date(Time.utc(2026, 11, 23), :week)).to eq("semaine du 23 nov. 2026")
    end

    it "keeps ISO in a locale without month names, whatever the host's handler does with a missing key; a pattern with none still applies" do
      expect(labels.date(day)).to eq("2026-11-28")
      expect(labels.date(moment)).to eq("2026-11-28 15:05")
      expect(labels.date(Time.utc(2026, 11, 1), :month)).to eq("2026-11")
      expect(labels.date(Time.utc(2026, 1, 1), :year)).to eq("2026")
      expect(labels.date(Time.utc(2026, 10, 1), :quarter)).to eq("T4 2026")

      allow(I18n).to receive(:localize).and_raise(I18n::MissingTranslationData.new(:fr, "date.abbr_month_names"))
      expect(labels.date(day)).to eq("2026-11-28")
    end

    it "lets the host override a pattern, and leaves anything but a date as it is" do
      translate(:en, data_teller: { formats: { date: "%d/%m/%Y" } })

      expect(described_class.new(locale: :en).date(day)).to eq("28/11/2026")
      expect(labels.date("2026-11-28")).to eq("2026-11-28")
      expect(labels.date(nil)).to be_nil
    end
  end

  # ADR 0017 D4: the unit from the column's name, the currency per tenant, the locale's delimiters.
  describe "amounts and numbers" do
    let(:registry) do
      DataTeller::Registry.new.tap do |registry|
        registry.register(DataTeller::Dataset.new(
          model_name: "Order", roles: %i[admin], tenant_path: %i[account],
          metrics: [ DataTeller::Metric.new(name: :count, aggregation: :count),
                     DataTeller::Metric.new(name: :revenue, aggregation: :sum, column: :total_cents, format: :money),
                     DataTeller::Metric.new(name: :fees, aggregation: :sum, column: :fee, format: :money),
                     DataTeller::Metric.new(name: :basket, aggregation: :ratio, of: %i[revenue count], format: :money),
                     DataTeller::Metric.new(name: :per_unit, aggregation: :ratio, of: %i[revenue count]) ],
          dimensions: [ DataTeller::Dimension.new(name: :total_cents, format: :money), DataTeller::Dimension.new(name: :ship_on) ]
        ))
      end.freeze!
    end

    def labels_in(locale, currency: nil) = described_class.new(locale: locale, registry: registry, tenant_model_name: "Account", currency: currency)

    it "shows money in the tenant's currency, from cents when the column says so, a ratio in its numerator's unit" do
      english = labels_in(:en, currency: "EUR")

      expect(english.metric_value(:orders, :revenue, 123_456)).to eq("€1,234.56")
      expect(english.metric_value(:orders, :fees, 1234.5)).to eq("€1,234.50")
      expect(english.metric_value(:orders, :basket, BigDecimal("4567.891"))).to eq("€45.68")
      expect(english.field_value(:orders, :total_cents, 99)).to eq("€0.99")
    end

    it "shows a currency without a symbol by its code, and an amount without a currency as a number" do
      expect(labels_in(:en, currency: "CHF").metric_value(:orders, :revenue, 123_456)).to eq("1,234.56 CHF")
      expect(labels_in(:en).metric_value(:orders, :revenue, 123_456)).to eq("1,234.56")
    end

    it "uses the locale's separators" do
      translate(number: { format: { separator: ",", delimiter: " " }, currency: { format: { format: "%n %u", separator: ",", delimiter: " " } } })
      french = labels_in(:fr, currency: "EUR")

      expect(french.metric_value(:orders, :revenue, 123_456)).to eq("1 234,56 €")
      expect(french.metric_value(:orders, :count, 12_345)).to eq("12 345")
      expect(french.metric_value(:orders, :per_unit, 1234.567)).to eq("1 234,57")
    end

    it "delimits counts, rounds the rest, and leaves a dimension's plain number as stored" do
      english = labels_in(:en)

      expect(english.metric_value(:orders, :count, 1_234_567)).to eq("1,234,567")
      expect(english.metric_value(:orders, :per_unit, 12.5)).to eq("12.5")
      expect(english.metric_value(:orders, :per_unit, nil)).to be_nil
      expect(english.field_value(:orders, :ship_on, 2026)).to eq(2026)
    end
  end

  describe ".shared" do
    it "lists the values of an enum that would read the same in a breakdown" do
      translate(activerecord: { attributes: { "order/status": { shipped: "Terminée", delivered: "Terminée", paid: "Payée" } } })
      warnings = described_class.shared(registry: DataTeller.registry, tenant_model_name: "Account", locales: %i[fr en])

      expect(warnings).to eq([ 'labels (fr): dataset orders: status shows shipped and delivered as "Terminée"; ' \
                               "give one its own label under data_teller.datasets.orders.values.status" ])
    end
  end

  describe ".missing" do
    it "lists, per locale and dataset, the names shown made readable" do
      translate(activerecord: { models: { order: "Commande" }, attributes: { order: { status: "Statut" } } })
      warnings = described_class.missing(registry: DataTeller.registry, tenant_model_name: "Account", locales: %i[fr])
      orders = warnings.find { |warning| warning.include?("dataset orders:") }

      expect(orders).to start_with("labels (fr): dataset orders: no label for metric revenue")
      expect(orders).to include("ordered_at", "segment paid").and(end_with("shown made readable"))
      expect(orders).not_to include("the dataset", "metric count", "status,")
    end
  end
end
