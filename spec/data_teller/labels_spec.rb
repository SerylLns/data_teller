require "rails_helper"

# ADR 0017 D1: the gem's key, then the host's ActiveRecord translations, then the name made readable. Never the raw identifier.
RSpec.describe DataTeller::Labels do
  subject(:labels) { described_class.new(locale: :fr) }

  around do |example|
    example.run
  ensure
    I18n.backend.reload!
  end

  def translate(locale = :fr, tree)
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
