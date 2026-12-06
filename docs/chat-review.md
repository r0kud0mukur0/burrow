# Hourly review of unarchived chats

In **Automations → Add automation**, enable **Review unarchived chats** and choose
an hourly interval. This is separate from the read-only weekly skill review.

Each eligible chat uses its own selected model, history, saved `/goal`, project
instructions and project knowledge. A schedule's model and ordinary job prompt do
not override these. The review continues previously authorized unfinished work,
or reports a specific owner decision or verified completion. Completed chats stay
open until their owner validates and archives them.

The server skips archived/deleted chats, archived projects, Plan chats, active or
queued runs, unanswered approvals/questions, explicitly cancelled runs, failed
runs that already need attention, and unchanged completed/blocked reviews. A run
that exhausted its per-turn budget can continue on the next review, within daily
limits; its saved progress is retained. A new
user message makes a completed or blocked chat eligible again. Stop, account and
admin restrictions, manual tool approval, daily autonomy budgets and per-run work
limits still apply. The worker handles chats sequentially, oldest reviewed first.
It does not bypass approvals or run unbounded work to satisfy a goal.

Review outcomes appear in the original chat. Completion and decision notices go
to Notifications and configured phone/WhatsApp channels; unchanged outcomes do
not produce a new hourly message. Failures use the normal chat attention alert.
Pausing or deleting the automation prevents admission of further chats; use Stop
in the active chat or Stop all runs to cancel work already admitted.

The API supports `chat_review: true` on `POST /v1/schedules` and PATCH. Use
`kind: "interval"`, `expr: "1h"`, and a timezone. `read_only` and `chat_review`
cannot both be true. Existing mobile clients can view, pause and delete these
automations; configure the review mode in the web editor.
