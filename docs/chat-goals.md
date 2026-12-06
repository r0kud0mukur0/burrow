# Chat goals

An individual chat can be archived independently of its project. On web, use
the chat's menu → Archive. On iOS, select the chat and use Archive in the
selection toolbar. Archived chats remain available through the list filter.

Send `/goal <intended outcome>` to save the end result for the current chat.
Send `/goal` to see it, or `/goal clear` to remove it. These commands are handled
by the server and need no model call. They do not start implementation. The same
message commands work through web, iOS, Android and WhatsApp.

For example:

```text
/goal Deliver a fully functional platform with all agreed features implemented and tested across web and mobile, including the admin portal, developer portal and testing environment. Report any missing requirements or tests explicitly before claiming completion.
```

The goal is owned by the chat owner and persists independently of the message
branch. Later replies receive it as context. A queued goal is applied when the
running chat consumes that message. Removing a queued command before it is read
does not change the goal. Goals are limited to 12,000 characters, and commands
with attachments are rejected rather than silently ignoring those attachments.

A successful reply is not proof that a goal is complete. The assistant is told
to account for all requirements and actual implementation/test evidence, and
to call out untested surfaces and owner decisions. This context instruction is
not an automatic verification engine.

Hourly review automation is a separate feature: it must distinguish active
work, owner decisions, unfinished work, and evidence of completion. Its policy
for automatic resumption and archiving must be chosen before activation.
