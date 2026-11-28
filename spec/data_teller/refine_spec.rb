require "rails_helper"

RSpec.describe "DataTeller.refine" do
  def refine_orders(&block)
    DataTeller::Loader.capture { DataTeller.refine(Order, &block) }.registry.dataset(:orders)
  end

  it "builds a dataset from the block and registers it" do
    dataset = refine_orders do
      roles :admin, :support
      synonyms "commande", "order"
      metric :revenue, sum: :total_cents, format: :money
      metric :avg_basket, ratio: %i[revenue count]
      dimension :status
      dimension :ship_on, time: true
      segment :paid, where: { status: :paid }
    end

    expect(dataset).to have_attributes(name: :orders, model_name: "Order", roles: %i[admin support], synonyms: %w[commande order])
    expect(dataset.metrics.keys).to contain_exactly(:count, :revenue, :avg_basket)
    expect(dataset.metrics[:revenue]).to have_attributes(aggregation: :sum, column: :total_cents, format: :money)
    expect(dataset.metrics[:avg_basket].dependencies).to eq(%i[revenue count])
    expect(dataset.dimensions[:ship_on].time).to be(true)
    expect(dataset.segments[:paid].where).to eq({ status: :paid })
  end

  # ADR 0012: no threshold unless declared; declared, every role but the ones named is held to it.
  it "declares a minimum group size, its unit and the exempt roles" do
    expect(refine_orders { roles :admin }.min_group_size).to be_nil

    size = refine_orders { min_group_size 5, of: :customer, except: :admin }.min_group_size
    expect(size).to have_attributes(minimum: 5, of: :customer, except: %i[admin])
    expect(refine_orders { min_group_size 3 }.min_group_size).to have_attributes(of: nil, except: [])
  end

  it "holds every role to the threshold unless one of them is exempt" do
    size = DataTeller::MinGroupSize.new(minimum: 5, except: %i[admin])

    expect(size.applies_to?(%i[support])).to be(true)
    expect(size.applies_to?(%i[support admin])).to be(false)
    expect(size.applies_to?(%i[analyst_added_later])).to be(true)
  end

  # ADR 0014: the grammar of a segment, no name, no roles.
  it "declares conditions always applied, in order" do
    dataset = refine_orders do
      always where: { status: %i[paid shipped] }
      always scope: :with_coupon
    end

    expect(dataset.always).to eq([ DataTeller::Always.new(where: { status: %i[paid shipped] }), DataTeller::Always.new(scope: :with_coupon) ])
    expect(refine_orders { roles :admin }.always).to eq([])
  end

  it "leaves the fingerprint of a dataset without an always condition as it was" do
    expect(refine_orders { roles :admin }.to_h).not_to have_key(:always)
    expect(refine_orders { always scope: :with_coupon }.to_h[:always]).to eq([ { scope: :with_coupon, where: nil } ])
  end

  # ADR 0016 D2: opt-in, with the columns of a list that names none.
  it "declares a dataset listable, with its default columns in order" do
    dataset = refine_orders { list default: [ :ordered_at, "customer.city", :status ] }

    expect(dataset.list.default).to eq(%i[ordered_at customer.city status])
    expect(refine_orders { roles :admin }.list).to be_nil
  end

  it "leaves the fingerprint of a dataset that cannot be listed as it was" do
    expect(refine_orders { roles :admin }.to_h).not_to have_key(:list)
    expect(refine_orders { list default: %i[status] }.to_h[:list]).to eq(default: %i[status])
  end

  it "reads the unit of an amount from its column, unless cents: says it, and keeps the fingerprint of what declares neither" do
    dataset = refine_orders do
      metric :revenue, sum: :total_cents, format: :money
      metric :fees, sum: :fee, format: :money
      dimension :total_cents, format: :money
      dimension :amount, format: :money, cents: true
      dimension :status
    end

    expect(dataset.metrics.values_at(:revenue, :fees).map(&:in_cents?)).to eq([ true, false ])
    expect(dataset.dimensions.values_at(:total_cents, :amount).map(&:in_cents?)).to eq([ true, true ])
    expect(dataset.to_h[:dimensions][:status]).not_to include(:format, :cents)
    expect(dataset.to_h[:metrics][:revenue]).to include(format: :money)
    expect(dataset.to_h[:metrics][:revenue]).not_to have_key(:cents)
    expect(dataset.to_h[:dimensions][:amount]).to include(format: :money, cents: true)
  end

  it "keeps the tenant path in order" do
    expect(refine_orders { tenant_path :customer, :account }.tenant_path).to eq(%i[customer account])
  end

  it "refuses an empty tenant path" do
    expect { refine_orders { tenant_path } }.to raise_error(DataTeller::DeclarationError, /tenant_path/)
  end

  it "accepts the model as a class or as a name" do
    registry = DataTeller::Loader.capture { DataTeller.refine("Order") { roles :admin } }.registry
    expect(registry.dataset(:orders).model_name).to eq("Order")
  end

  it "adds the implicit count metric unless it is declared" do
    expect(refine_orders { roles :admin }.metrics[:count]).to have_attributes(aggregation: :count, roles: nil)
  end

  it "lets the developer restrict the implicit count" do
    dataset = refine_orders do
      roles :admin, :support
      metric :count, roles: :admin
    end

    expect(dataset.metrics[:count].roles).to eq([ :admin ])
  end

  describe "declaration errors" do
    it "needs a block" do
      expect { DataTeller::Loader.capture { DataTeller.refine(Order) } }.to raise_error(DataTeller::DeclarationError, /block/)
    end

    it "rejects a minimum group size that protects no one or is not a number" do
      [ 1, 0, "5", 5.0 ].each do |minimum|
        expect { refine_orders { min_group_size minimum } }.to raise_error(DataTeller::DeclarationError, /min_group_size must be an Integer of at least 2/)
      end
      expect { refine_orders { min_group_size 5, of: "customer.id" } }.to raise_error(DataTeller::DeclarationError, /min_group_size of: name must match/)
    end

    it "rejects a metric without an aggregation, or with two" do
      expect { refine_orders { metric :revenue } }.to raise_error(DataTeller::DeclarationError, /give an aggregation/)
      expect { refine_orders { metric :x, sum: :a, avg: :b } }.to raise_error(DataTeller::DeclarationError, /one aggregation/)
    end

    it "rejects an aggregation outside the closed set" do
      expect { refine_orders { metric :x, median: :a } }.to raise_error(DataTeller::DeclarationError, /aggregation/)
    end

    it "rejects a lambda where a column is expected (no free code in metrics)" do
      expect { refine_orders { metric :x, sum: -> { 1 } } }.to raise_error(DataTeller::DeclarationError, /column name/)
    end

    it "reports unknown options as declaration errors, with the model name" do
      expect { refine_orders { dimension :status, colour: :red } }
        .to raise_error(DataTeller::DeclarationError, /Order.*colour/)
      expect { refine_orders { segment :paid, where: { status: :paid }, order: :asc } }
        .to raise_error(DataTeller::DeclarationError, /Order/)
    end

    it "rejects a lambda in a segment" do
      expect { refine_orders { segment :today, where: -> { Date.today } } }.to raise_error(DataTeller::DeclarationError, /where: must be a non-empty Hash/)
    end

    it "rejects an always condition with both forms, neither, a lambda or a relative offset" do
      expect { refine_orders { always } }.to raise_error(DataTeller::DeclarationError, /always: give exactly one of where: or scope:/)
      expect { refine_orders { always where: { status: :paid }, scope: :with_coupon } }.to raise_error(DataTeller::DeclarationError, /always: give exactly one/)
      expect { refine_orders { always where: -> { Date.today } } }.to raise_error(DataTeller::DeclarationError, /always: where: must be a non-empty Hash/)
      expect { refine_orders { always where: { ship_on: { days_ago: 30 } } } }.to raise_error(DataTeller::DeclarationError, /relative offset/)
      expect { refine_orders { always scope: :paid, roles: :admin } }.to raise_error(DataTeller::DeclarationError, /Order.*roles/)
    end

    # ADR 0017 D4: an unknown format used to be ignored in silence.
    it "rejects a format that is not money, money on a count, and a cents flag that is not a boolean" do
      expect { refine_orders { metric :revenue, sum: :total_cents, format: :currency } }.to raise_error(DataTeller::DeclarationError, /format must be one of \[:money\]/)
      expect { refine_orders { metric :buyers, count_distinct: :customer_id, format: :money } }.to raise_error(DataTeller::DeclarationError, /never money/)
      expect { refine_orders { dimension :total_cents, format: :percent } }.to raise_error(DataTeller::DeclarationError, /format must be/)
      expect { refine_orders { dimension :total_cents, format: :money, cents: "yes" } }.to raise_error(DataTeller::DeclarationError, /cents must be true or false/)
    end

    it "rejects a list with no column, too many, a duplicate or something that is not a name" do
      expect { refine_orders { list default: [] } }.to raise_error(DataTeller::DeclarationError, /list: default: needs at least one/)
      expect { refine_orders { list default: (1..9).map { |i| :"d#{i}" } } }.to raise_error(DataTeller::DeclarationError, /at most 8/)
      expect { refine_orders { list default: %i[status status] } }.to raise_error(DataTeller::DeclarationError, /twice/)
      expect { refine_orders { list default: [ "status; drop" ] } }.to raise_error(DataTeller::DeclarationError, /not a dimension name/)
      expect { refine_orders { list default: [ :"a.b.c.d" ] } }.to raise_error(DataTeller::DeclarationError, /not a dimension name/)
      expect { refine_orders { list } }.to raise_error(DataTeller::DeclarationError, /Order.*default/)
    end

    it "rejects a duplicate name inside a dataset and a dataset declared twice" do
      expect { refine_orders { dimension :status; dimension :status } }.to raise_error(DataTeller::DeclarationError, /twice/)
      expect do
        DataTeller::Loader.capture do
          2.times { DataTeller.refine(Order) { roles :admin } }
        end
      end.to raise_error(DataTeller::DeclarationError, /twice/)
    end
  end
end
