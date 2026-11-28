# ADR 0017 — Labels: what the palette shows instead of declared names

Status: accepted (2026-11-28, D1-D5 decided one at a time)

Context: T45. In the first real integration, the palette showed raw identifiers to the end user: the dataset and metric names over the
result, column headers (`count`, `start_date`), enum values, ISO dates, in an interface in another language. ADR 0004 D1 put labels in I18n,
in the gem's own namespace, and nothing was built. The host app already translated most of these names for its own screens: its models
(`activerecord.models`) and their columns (`activerecord.attributes`). Some of those translations were written for a form ("Title -
optional"), and its enum values followed a convention of its own: Rails has none.

## D1 — Where a label comes from: the gem's key, then the host's ActiveRecord translations, then the name made readable (decided, "B")

In the user's locale (`c.locale`), the first that exists:

| Name | 1. Override | 2. Host translation | 3. Fallback |
|---|---|---|---|
| Dataset | `data_teller.datasets.<dataset>.label` | `Model.model_name.human(count: 2)` | `orders` gives "Orders" |
| Dimension | `data_teller.datasets.<dataset>.dimensions.<name>` | `Model.human_attribute_name(column)` | `ordered_at` gives "Ordered at" |
| Metric | `data_teller.datasets.<dataset>.metrics.<name>` | the gem's own `count` ("Count", "Nombre") | `avg_basket` gives "Avg basket" |
| Segment | `data_teller.datasets.<dataset>.segments.<name>` | none | `with_coupon` gives "With coupon" |

- **A path** (`customer.city`) is labelled by the association on the dataset, then the dimension on the dataset it reaches, each through
  the same order: "Customer › City". Two columns named "City" in one list stay apart.
- **The override is per name**, for the label written for a form, or a word the host uses differently on its own screens.
- **The fallback is never the raw identifier**: a host with no translation at all gets readable English, not `ordered_at`.
- `rake data_teller:check` lists, per available locale, the names that fall back to step 3, as warnings (ADR 0004 D6 already planned
  missing I18n keys as warnings). The boot does not: a missing label never stops an app.

Why: zero setup on an app that translates its models, which a Rails app in a language other than English usually does; one place to
correct what does not fit; the gem's namespace stays the one ADR 0004 D1 chose, now as an override rather than the only source.

Security: labels come from files the developers wrote (the host's and the gem's) and are escaped by ERB like every answer, so no sentence
shown to a user comes from the LLM (ADR 0001 D5). Only names already shown are labelled: a label never reveals a column the role does not
see. Performance: one I18n lookup per name shown, memoised per locale for a request.

Rejected: the gem's namespace only (ADR 0004 D1 as written: every host copies what it already translated, and without that file everything
stays raw); a `label:` option in the DSL (one language, and vocabulary back in the declarations, against ADR 0004 D1).

## D2 — Enum values: the gem's key, then the host's hook, then the form Rails reads, then the value made readable (decided, "C")

```ruby
c.enum_label { |model, column, value| model.human_enum(column, value) }   # optional: the host's own convention
```

In the user's locale, the first that gives a label:

1. `data_teller.datasets.<dataset>.values.<dimension>.<value>`, the override.
2. `c.enum_label`, when set, with the model, the column and the value's name.
3. `activerecord.attributes.<model>/<column>.<value>`, the form `human_attribute_name("status.paid")` reads. Only this key: Rails then
   tries keys shared by every model (`attributes.paid`), where a word may mean something else.
4. The value made readable: `paid` gives "Paid".

- **The hook can't break an answer**: an error (logged, not swallowed in silence), or anything but a non-empty string, moves on to step 3.
  So does the string `I18n.t` returns for a missing key ("Translation missing: fr.activerecord.enums..."): a host helper built on `I18n.t`
  returns it instead of raising, and the palette would show it. It is called with enum names only, a closed set read from the database,
  never with a value the user typed.
- Enum values only: a free-text column (a city) is shown as stored.

Why: Rails has no convention for enum values, and hosts each have one (an `activerecord.enums` tree and a helper, a gem). One line
plugs the host's own; a host that follows the form Rails reads sets nothing.

Security: the hook is the developers' code, at the trust level of the declarations; its result is escaped by ERB like every label.
Performance: one lookup per distinct value, memoised for the request: a page of 50 rows has a handful of statuses.

Rejected: the gem's key only (each host copies translations it already has); the gem's key and the Rails form only (a host with its
own convention, the common case seen so far, gets raw values or copies them).

## D3 — Dates: the gem's patterns, the host's month names, ISO when a locale has none (decided, "B")

| Value | Key | en | fr |
|---|---|---|---|
| A date | `data_teller.formats.date` | `%-d %b %Y` (28 Nov 2026) | `%-d %b %Y` (28 nov. 2026) |
| A date and time | `data_teller.formats.time` | `%-d %b %Y %H:%M` | `%-d %b %Y %H:%M` |
| A group by day | `data_teller.formats.day` | as a date | as a date |
| By week | `data_teller.formats.week` | `week of %-d %b %Y` | `semaine du %-d %b %Y` |
| By month | `data_teller.formats.month` | `%B %Y` (November 2026) | `%B %Y` (novembre 2026) |
| By quarter | `data_teller.formats.quarter` | `Q%{quarter} %Y` | `T%{quarter} %Y` |
| By year | `data_teller.formats.year` | `%Y` | `%Y` |

- **`I18n.l` resolves the pattern** with the host's `date.month_names`, `date.abbr_month_names` (from `rails-i18n` or its own files),
  so the names match the rest of the app. A host overrides a pattern by defining the key in its own locale files.
- **A locale with no month names keeps ISO** (`2026-11-28`, `2026-11` for a month), detected the same way as in D2: `I18n.l` returns
  "Translation missing: fr.date.abbr_month_names" instead of raising.
- **A time is shown in the tenant's time zone**, as now; a group's bucket is already computed in it (ADR 0005).
- A group needs its granularity at display time: the palette reads it from the query's `group_by`, in the order of the columns.

Why: Rails' default formats are made for a sentence, not a table: `:default` for a time ends with the zone offset, `:short` has no year,
so a list reaching last year would be ambiguous. The gem's patterns fit a table; the host's names keep the app's language.

No new dependency: `rails-i18n` stays the host's choice.

Rejected: the host's formats (`I18n.l(time, format: :short)`: no year, offsets); ISO everywhere with readable buckets only (unambiguous,
but foreign in an interface in another language).

## D4 — Amounts: the unit from the column's name, the currency per tenant (decided, "A")

```ruby
metric :revenue, sum: :total_cents, format: :money    # a `_cents` column: divided by 100
metric :fees,    sum: :fees,        format: :money    # otherwise, in the currency's unit
dimension :price, column: :amount, format: :money, cents: true   # a column in cents without the suffix

c.tenant do
  model Account
  resolve { |user| user.account }
  currency { |account| account.currency }   # like time_zone; or c.currency = "EUR" for every tenant
end
```

- **`format:` becomes a closed list**, `:money` or nothing, checked at boot: an unknown format was ignored in silence until now.
- **The unit follows the money-rails convention**: a column ending in `_cents` holds hundredths. `cents: true` or `cents: false` says it
  for a column that does not follow it. A ratio is in the unit of its numerator; `count` and `count_distinct` are never money.
- **Dimensions take `format:` too**, so a price column in a list or a group reads as money.
- **The currency** comes from the tenant's `currency` block, else `c.currency`. It must look like an ISO 4217 code (`/\A[A-Z]{3}\z/`),
  else the amount is shown without one. Its symbol comes from `data_teller.currencies.<CODE>` (shipped for a few currencies), else the
  code ("1 234,56 CHF"). `number_to_currency` lays it out with the host's `number.currency.format`.
- **Every number** takes the locale's delimiters ("1 234"); an average or a ratio is rounded to 2 decimals.

Why: every `format: :money` declared so far reads a `_cents` column, the convention most Rails apps follow, so existing declarations show
the right amount without a change; a multi-tenant app has tenants in several currencies.

Security: a tenant's currency is read from the database; it is shown only when it has the shape of a code, and escaped like every label.
Not decided here: a filter written in units ("over 500 euros") on a column in cents. That is the model's job, measured with the eval.

Rejected: two explicit formats, `:money` in units and `:cents` (every existing `format: :money` would show 100 times too much, and the
boot cannot see it), one currency for the whole app (wrong for tenants in several countries); no currency at all (an amount without a
symbol reads as a count).

## D5 — Where labels appear: every name shown, and the filters, a free value only when the user typed it (decided, "A")

- **Column headers**, a compare's previous column included ("Revenue (previous period)", from `data_teller.outcome.previous`).
- **The line saying what was understood**: dataset, metric or "list", period in D3's formats, and the filters: "Orders · Count · paid ·
  City = Lyon · 1 Nov 2026 → 30 Nov 2026".
- **Clarification options**, as ADR 0001 D5 planned: "Orders" and "Invoices", not `orders` and `invoices`.
- **A filter's value is shown when it cannot carry the model's text**: a segment, an enum value (D2), a boolean, a date (D3), a number
  (D4 for money). A free value (a city) is shown only when it appears as is in the user's question, case aside: then it is the user's
  text shown back, not the model's. Otherwise the line says the column was filtered ("City: filtered").

Why: a count with no context can mislead ("3" what?), and the filters are what a user checks first ("Lyon" or "Lyons"?). Showing a value
the model wrote would break ADR 0001 D5: a question can steer the model into writing any string in a filter.

Security: the line is built from labels (D1-D4) and from the user's own question; the model's strings are compared, never shown.

Rejected: the filters without any free value ("City: filtered" every time: the check users need most is lost); no filters on the line
(as before: an answer with a filter applied reads as one without).

## Consequences

- A `Labels` object, per locale and catalog, used by the views: datasets, metrics, dimensions and paths, segments, enum values, dates
  by granularity, amounts. The views stop printing declared names.
- Configuration: `c.enum_label`, `c.currency`, `currency` in `c.tenant`; `format:` on dimensions, a closed list, `cents:`.
- The palette reads what it needs per column from the query and the declarations (`AnswerView`): its dimension or metric, its
  granularity, its format. The result is unchanged.
- The gem ships en and fr keys for `count`, the date patterns, a few currencies and the outcome line.
- `rake data_teller:check` warns, per available locale, about the names that fall back to a readable name, and about a locale with no
  month names.
- No prompt change: labels are not sent to the model. Whether they should is its own ticket, measured with the eval (the host's word for
  a dataset is the word its users type).
