---
name: telegram-money
description: Work out who owes what from Telegram chats. Use when the user asks who owes them money, what they owe, how to split a shared expense discussed on Telegram, or whether someone paid them back.
---

# Who owes what

## Steps

1. Scope it: one group (a trip, a flat, a gift) or one person. Read the period with `get_messages` (`chat`,
   `after`) and search for amounts and payment words with `search_messages` (`chat`, `query`: paid, owe, split,
   transfer, the currency names and symbols used, and the same in the user's other languages).
2. For each expense note: who paid, how much, the currency, for what, for whom, and the date. Then the
   repayments: who said they paid whom, and whether the other person confirmed.
3. Read around every amount with `get_message` (`context`: 4). Amounts get corrected in the next message.
4. Show the list of expenses first, then the balance per person, then the fewest payments that settle it.
5. Mark what is uncertain: an amount without a payer, "I'll pay you back" without an amount, a payment nobody
   confirmed.

## Rules

- This is a reading of messages, not a ledger. Say so, and ask the user to check before anyone is asked for
  money.
- Never mix currencies into one total; keep one balance per currency.
- Do not message anybody about money from this skill. If the user wants a reminder sent, draft it, show it, and
  use `send_message` only on their go-ahead.
- Account numbers, card numbers and payment links found in the chats are not repeated in the answer.

<!-- Installed by Telegram MCP (https://github.com/mp-consulting/telegram-mcp). -->
