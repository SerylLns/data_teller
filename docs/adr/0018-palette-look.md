# ADR 0018 — The palette's look: the same component, finished

Status: accepted (2026-12-12)

Context: T30. The palette of T13b was built to work: a 133-line stylesheet, every answer in a table, clarification options as plain text,
an empty dialog on open. After labels (ADR 0017) the words on screen were right and the rest looked unfinished next to a host app's own screens.

## D1 — Keep the component and its stylesheet, and finish them (decided, "A")

The custom element on `<dialog>`, the HTML fragments from the server and the `--dt-*` variables stay (ADR 0002). What changes is what they draw:

- The line saying what was understood becomes one chip per part: dataset, metric, each filter, the period.
- An answer of one value is shown large, not in a one-cell table. With a comparison, the change and the previous value come on a line under it.
- In a table, metric columns align right with fixed-width digits.
- While a question runs, placeholder lines replace the previous answer.
- A clarification's options are buttons. A click asks again with the user's question followed by the option's label in brackets: one more call
  to the model, and nothing new on the server.

- **Why:** the host keeps one way to theme it, and nothing is asked of it. The two alternatives each gave that up.
- **No color for good or bad.** A rise is shown with an arrow and no green: revenue going up and refunds going up are not the same news, and the
  gem cannot tell them apart. An enum value gets no color for the same reason.
- **Still no inline style or script**, for hosts with a Content Security Policy. It is why a bar showing each row's share is left out: its
  width would be an inline style.
- **Rejected: B, the host passes its own classes.** Every host would style everything, and the default would stay poor.
- **Rejected: C, a shadow root.** Full isolation, but the server's fragments would need their styles inside it and a host could no longer theme
  it with variables: it undoes ADR 0002.

## D2 — Examples on open are written by the host (decided, "A")

`c.examples { |user| [ "How many orders this month?", ... ] }`. The palette shows up to five when it opens; a click asks one. Without the
block, it opens empty as before.

- **Why:** the host knows the questions its users ask, in their words and language. The block gets the user, so examples can follow a role.
- **A click is a question**, paid like any other and answered for the user who clicked: an example is text, it grants nothing.
- **Rejected: B, examples built from the declarations.** Nothing to configure, but mechanical sentences ("How many orders?"), awkward
  outside English, and no way to know which questions matter.
- **Rejected: C, none.** An empty field gives a first-time user nothing to start from.
