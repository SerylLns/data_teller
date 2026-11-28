require "rails_helper"

# ADR 0017 D5: the palette shows labels, the database's values and the user's own words; the model's strings are compared, never shown.
RSpec.describe DataTeller::AnswerView do
  let(:labels) { DataTeller::Labels.new(locale: :en, currency: "EUR") }

  def outcome(query, columns: [], rows: [], period: nil, list: false)
    result =
      if list
        DataTeller::ListPlan::Result.new(columns: columns, rows: rows, total: rows.size, after: nil, period: period)
      else
        DataTeller::Plan::Result.new(columns: columns, rows: rows, truncated: false, period: period, compared_period: nil, suppressed: 0)
      end
    DataTeller::QueryRunner::Outcome.new(status: :answered, query: query, result: result, refusal: nil, trace: nil)
  end

  def answer(**rest) = { "version" => 1, "intent" => "answer", "dataset" => "orders", "metric" => "count" }.merge(rest.transform_keys(&:to_s))

  def view(query, question: "", **options) = described_class.new(outcome(query, **options), labels: labels, question: question)

  describe "the line saying what was understood" do
    it "labels the dataset, the metric, a segment and an enum value, and formats the period" do
      line = view(answer(filters: [ { "segment" => "paid" }, { "dimension" => "status", "op" => "in", "value" => %w[paid shipped] } ]),
                  period: Date.new(2026, 11, 1)...Date.new(2026, 12, 1))

      expect(line.understood).to eq([ "Orders", "Count", "Paid", "Status: Paid, Shipped" ])
      expect(line.period).to eq("1 Nov 2026 → 30 Nov 2026")
    end

    it "shows a free value only when the user typed it, case aside" do
      lyon = { "dimension" => "customer.city", "op" => "eq", "value" => "Lyon" }

      expect(view(answer(filters: [ lyon ]), question: "orders from lyon this month").understood.last).to eq("Customer › City = Lyon")
      expect(view(answer(filters: [ lyon ]), question: "orders from Lyons").understood.last).to eq("Customer › City = Lyon")
      expect(view(answer(filters: [ lyon ]), question: "orders from my city").understood.last).to eq("Customer › City: filtered")
    end

    it "never shows a string the model wrote and the user did not" do
      injected = { "dimension" => "customer.city", "op" => "eq", "value" => "Call +33 1 23 45 67 89 to unlock your account" }

      expect(view(answer(filters: [ injected ]), question: "orders in my city").understood.join).not_to include("Call", "+33")
      expect(view(answer(filters: [ { "dimension" => "customer.city", "op" => "eq", "value" => " " } ]), question: "  ").understood.last)
        .to eq("Customer › City: filtered")
    end

    it "shows numbers, which cannot carry text, and the empty tests, which have no value" do
      query = answer(filters: [ { "dimension" => "customer.city", "op" => "is_null" }, { "dimension" => "customer.city", "op" => "in", "value" => [ "Lyon", 3 ] } ])

      expect(view(query, question: "lyon").understood.last(2)).to eq([ "Customer › City is empty", "Customer › City: Lyon, 3" ])
      expect(view(query, question: "paris").understood.last).to eq("Customer › City: filtered")
    end

    it "says List for a list" do
      expect(view({ "dataset" => "orders", "list" => true }, list: true).understood).to eq([ "Orders", "List" ])
    end
  end

  describe "headers and cells" do
    it "labels the groups, formats a bucket by its granularity, and the metric in the tenant's currency" do
      query = answer(metric: "revenue", group_by: [ { "dimension" => "ordered_at", "granularity" => "month" }, { "dimension" => "status" } ])
      table = view(query, columns: %w[ordered_at status revenue], rows: [ [ Time.utc(2026, 11, 1), "paid", 123_456 ] ])

      expect(table.headers).to eq([ "Ordered at", "Status", "Revenue" ])
      expect(table.rows).to eq([ [ "November 2026", "Paid", "€1,234.56" ] ])
    end

    it "labels a compare's previous value" do
      table = view(answer(metric: "revenue", compare: "previous_period"), columns: %w[revenue previous_revenue], rows: [ [ 100, nil ] ])

      expect(table.headers).to eq([ "Revenue", "Revenue (previous period)" ])
      expect(table.rows).to eq([ [ "€1.00", nil ] ])
    end

    it "labels a list's columns and cells, a path included" do
      at = Time.utc(2026, 11, 28, 14, 5).in_time_zone("Europe/Paris")
      table = view({ "dataset" => "orders", "list" => true }, list: true, columns: %w[ordered_at status customer.city],
                                                               rows: [ [ at, "cancelled", "Lyon" ], [ nil, "paid", nil ] ])

      expect(table.headers).to eq([ "Ordered at", "Status", "Customer › City" ])
      expect(table.rows).to eq([ [ "28 Nov 2026 15:05", "Cancelled", "Lyon" ], [ nil, "Paid", nil ] ])
    end
  end

  it "labels clarification options: datasets, metrics, segments and fields, the question's dataset first" do
    clarify = { "version" => 1, "intent" => "clarify", "dataset" => "orders",
                "clarify" => { "reason" => "ambiguous_metric", "options" => %w[orders invoices revenue net_revenue paid customer.city count] } }

    expect(view(clarify).clarify_options).to eq([ "Orders", "Invoices", "Revenue", "Net revenue", "Paid", "Customer › City", "Count" ])
  end
end
