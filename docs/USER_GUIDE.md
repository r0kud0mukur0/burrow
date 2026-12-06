# Burrow user guide

This guide shows how to use Burrow day to day in the web app, the iPhone app and the `burrow` command-line tool. All three talk to the same server, so a chat you start on one appears on the others.

If you run the server, start with [Self-hosting](SELF_HOSTING.md) or one of the deployment guides; [Admin tasks](#admin-tasks) at the end covers managing people.

**Contents:** [Signing in](#signing-in) · [Finding your way around](#finding-your-way-around) · [Chats](#chats) · [Projects](#projects) · [Artifacts and knowledge](#artifacts-and-knowledge) · [Automations](#automations) · [Memory](#memory) · [Integrations](#integrations) · [Settings](#settings) · [Admin tasks](#admin-tasks) · [CLI cheat sheet](#cli-cheat-sheet)

## Signing in

You need the server's address (for example `https://burrow.example.com`) and a Burrow account. Accounts are created by the server's admin, either directly or with an invite code.

### Web

1. Open the server address in your browser.
2. If the server uses Cloudflare Access, complete the Cloudflare login first.
3. Enter your email and password and choose **Sign in**.
4. If the admin set a temporary password, Burrow asks you to choose a new one (at least 10 characters).

Have an invite code instead? Choose **Have an invite code?** on the sign-in page, then enter the code, your name, email and a password.

### iPhone

1. Open Burrow. Under **Server**, enter the server address.
2. Under **Account**, enter your email and password.
3. Choose the **Connection type** your admin told you to use:
   - **Direct** for a normal HTTPS address.
   - **Cloudflare Access**, then fill in **Client ID** and **Client Secret** from your admin.
   - **Tailscale** for a `.ts.net` address. Turn Tailscale on first; **Open Tailscale** takes you there.
4. Choose **Sign in**.

To change the server or connection later, go to **Settings → Server connection**.

### CLI

```sh
burrow login
```

It asks for the server address, the connection type (`[d]irect`, `[c]loudflare Access` or `[t]ailscale`), any service token, then your email and password. Check the connection any time with `burrow check`. With an invite code, run `burrow register --invite CODE --server https://burrow.example.com`. Installing the CLI is covered in [Connecting clients](CONNECTING.md#cli).

## Finding your way around

Burrow has five main places. On the web they are in the rail on the left; on iPhone they are the tabs at the bottom.

| Place | What's there |
|---|---|
| **Chats** | Your conversations, projects, and the **Notifications** bell. |
| **Automations** | Prompts Burrow runs on a schedule, and their results. |
| **Memory** | What Burrow remembers about you, skills, things waiting for your review, and Quick notes. |
| **Integrations** | Connected apps and services, approvals, background tasks and shared files. |
| **Settings** | Your account, custom instructions, devices and, for admins, server administration. |

On the web, the top of the Chats list also has:

- **Notifications** (the bell), with a badge for unread items.
- **Library**, a menu that opens **Projects**, **Artifacts** and **Knowledge**.
- **New**, a menu with **New chat**, **New chat in project…**, **New chat from preset…** and **New project**.

## Chats

### Start a chat

1. **Web:** choose **New → New chat**. **iPhone:** tap the new-chat button in Chats. **CLI:** `burrow chat "your message"`.
2. Type your message. Type `/` in the web message box to insert a saved prompt or run a command.
3. Send. The reply streams in; on the web, **Stop** ends it early.

You can leave and come back: a reply keeps running on the server and continues on any device.

### Subscriptions: Claude, Codex and Kimi

**Settings → Subscriptions** is where you add the plans you already pay for: Claude (Pro or Max), ChatGPT for Codex, and Kimi. Tap one and **Sign in**; Burrow shows a link, you approve the sign-in on the provider's website, and paste any code it gives you (Kimi needs no code). Your sign-in stays inside your own workspace and Burrow never sees your password. Kimi isn't preinstalled: tap **Install** first, which downloads the official Kimi Code tool into your workspace.

**More than one account.** Under each subscription, **Add another account** asks for a short name like *work* or *personal*, then signs you in to it. When you pick plain **Claude** in a chat or role, Burrow uses your main account and moves to the next one if an account hits its usage limit. To use one account only, pick it by name ("Claude · work") or write it in a role as `claude.work:claude-opus-5-5@high`. **Remove** (swipe on iPhone) signs a named account out and deletes its sign-in. **CLI:** `burrow provider add-account claude work`, `burrow provider login claude.work`, `burrow provider remove-account claude.work`, `burrow provider install kimi`.

### Chat with Claude, Codex or Kimi

If you've signed in (**Settings → Subscriptions**), the model picker lists them under **Claude (any of your accounts)**, **Codex (any of your accounts)** and **Kimi**, plus a group for each named account: the default model plus named ones such as Opus 5.5, Sonnet 5.5 or GPT-6 Astra. Each has an effort choice next to the model name, like your local model: **Default**, **Low**, **Medium**, **High**, **Extra high**, and **Max** for Claude. They use your own sign-in and its usage limits, and work even when your local model is down; the picker then says the local model isn't reachable. Kimi runs its default model, with no effort choice, and answers without Burrow's tools.

In **Build** mode they can use Burrow's tools, the same ones a chat on your local model has: web search, memory, your files and knowledge, projects, connectors, your workspace, and **ask_local_model** to ask your own local model. Each tool call shows in the chat, and actions that need your approval still ask you. In **Plan** mode they answer without tools. The reply text arrives at once when it is done rather than word by word. **CLI:** `burrow chat -m codex:gpt-6-astra@high "…"`, or `burrow use-model claude`.

### Chat with cloud models (your own API keys)

Add a service under **Settings → Cloud APIs → Add API**: pick OpenRouter, OpenAI, Anthropic, Google Gemini, Groq, or **Other** for any OpenAI-compatible address, and paste your API key. The key is stored encrypted and never shown again (you'll see only its last four characters). Then choose which of the service's models to keep; they appear in the model picker under the connection's name, each with **Default**, **Low**, **Medium** and **High** effort. They work like a chat on your local model, with tools, memory and approvals, and usage is billed to your key. You can change the kept models, replace the key, rename or delete a connection at any time. If your admin has turned cloud APIs off, the page says so. Only public services can be added; an admin can also add one on your own network. **CLI:** `burrow api add --service openrouter --key-stdin`, `burrow api models openrouter --search claude`, `burrow api keep openrouter anthropic/claude-sonnet-5.5`.

### Roles: advisor, critic and your own

A role is a name you choose for a job, like **advisor**, **critic** or **translator**, with a one-line purpose, optional instructions ("You're a cautious financial advisor; point out risks first") and up to four models in order: the first answers and the others are backups if it fails. Models can be your local model, any engine model, Claude, Codex or Kimi (any of your accounts, or one account by name, like `claude.work`), or a cloud model. Manage them in **Settings → Roles**; a change applies from your next message, so you can point **advisor** at Opus today and at a cloud model tomorrow.

Use a role by name:

- **In custom instructions:** "Before any money advice, ask the advisor role and include its view."
- **In a message:** `@advisor what do you think of this plan?`

The assistant asks the role and says which model answered. This works in chats on your local model, cloud models, and Claude or Codex (where the tool is called **ask_role**). Roles in **Work** mode can edit the current project (Claude, Codex or your local model only); the others give advice. Burrow starts you with consultant, planner, coder, reviewer and qa, which you can edit or delete like any other role. If you rename or delete a role that your custom or project instructions still mention, Settings warns you so the instruction doesn't quietly stop working. The role named **advisor** is also the list the **Review** button uses, so changing one changes the other. **CLI:** `burrow roles add advisor --model claude:claude-opus-5-5@high --model local --about "Second opinion on money"`, `burrow roles edit advisor --rename critic`.

### Modes: Build and Plan

Each chat has a mode, shown as **Build** and **Plan** next to the message box.

- **Build** lets Burrow use its tools: search the web, read your files and, if your server has workspaces, run commands and edit files.
- **Plan** drafts an approach without running tools. Use it to agree on a plan before anything changes.

On the CLI: `burrow chat --mode plan "Plan the migration"`, or switch an existing chat with `burrow chat mode CHAT build`.

### Models and effort

On the web, the **Model** menu below the message box picks the model for the next message, and **Effort** picks how hard it should think when the model offers levels. Presets (**New → New chat from preset…**) start a chat with a saved model, instructions and settings. On the CLI, `burrow model list` shows the models and `burrow model use MODEL` sets your default; `-m MODEL` overrides it for one message.

### Attach files and knowledge

1. Choose **Attach files or knowledge** (the paperclip) next to the message box.
2. Pick **Upload files…**, **Stored files & connector uploads…**, or a knowledge base under **Knowledge**.
3. Write what you want done with them and send.

Small documents are given to the model whole; large ones are searched and the relevant parts are included with citations. The CLI equivalent is `burrow chat --attach report.pdf "Summarize the findings"`, or `--kb NAME` for a knowledge base. Piped text is added to the message: `git diff | burrow chat Review this diff`.

### Find, pin, rename, archive and delete

- **Search:** type in **Search chats** at the top of the list. CLI: `burrow chat list -s invoice`.
- **Chat actions (web):** open a chat's **⋯** menu in the list for **Open in split view**, **Rename**, **Pin**/**Unpin**, **Move to folder**, **Tags**, **Share link**, **Archive** and **Delete**. Clicking the title of an open chat also renames it.
- **Chat actions (iPhone):** touch and hold a chat for **Pin chat**, **Move to folder**, **Tags**, **Share link**, **Select** and **Delete**; swipe left to delete.
- **Several at once:** choose **Select chats** (web) or **Select** (iPhone), tick chats, then **Pin**, **Archive** or **Delete**.
- **Archived chats** leave the list but are kept. On the web, open the filter button next to **Recents** and set **Show** to **Archived chats**. CLI: `burrow chat list --archived` and `burrow chat restore CHAT`.
- **Edit and regenerate:** CLI `burrow chat edit` and `burrow chat regenerate` replace your last message or the last reply.

### Share a link to a chat

1. Choose **Share link** from the chat's menu.
2. Choose **Create link**, then **Copy**.

The link opens a read-only snapshot of the chat as it is now, on your server. Later messages aren't included until you choose **Update snapshot**. **Stop sharing** revokes the link. CLI: `burrow chat share CHAT --yes`, `burrow chat unshare CHAT`, and `burrow chat shares` to list all your links.

### The chat inspector

On the web, the buttons at the top right of a chat open the inspector beside the conversation: **Artifacts**, **Knowledge**, **Files**, **Changes**, **Terminal** and **Browser**. **Chat tools** (the **⋯** button) also has **Background tasks**, **Quick notes** and **Side chat**. Selecting the open panel again closes it.

**Files**, **Changes**, **Terminal** and **Browser** need a project with a workspace on a server that has sandboxes set up; see [Chat workspace](CHAT-WORKSPACE.md). On iPhone, the inspector opens as a sheet.

## Projects

A project keeps related chats, instructions, knowledge, artifacts and goals together. Chats in a project share its instructions, knowledge and files.

### Create a project

1. **Web:** choose **New → New project**, or **Library → Projects → New project**.
2. Enter a **Project name** and choose a **Location**: **New private project** (gets its own folder on the server) or an **Existing connected workspace**.
3. Choose **Create project**.

CLI: `burrow project create Website`. On iPhone, projects appear in Chats; tap one to see its chats, or touch and hold it to open the project page.

### The project page

The tabs are **Chats**, **Artifacts**, **Knowledge**, **Goals** and **Map**.

- **Chats:** the project's conversations. **New chat** starts one inside the project. CLI: `burrow project new-chat Website` or `burrow chat --project Website "message"`.
- **Artifacts:** documents, boards and sheets made in the project.
- **Knowledge:** files and knowledge bases pinned to the project, which every project chat can use. CLI: `burrow project knowledge add`.
- **Goals:** goals and plan items, each with acceptance criteria and evidence. CLI: `burrow plan` and `burrow criteria`.
- **Map:** a feature and file map with connections, where each entry records its evidence and how fresh it is. Select an entry to see its possible impact.

### Project settings

Choose **Project settings** on the project page. The sheet has:

- **Name**, with **Save name**.
- **Instructions** added to every chat in the project, for example "Run cargo test before saying a change is done." CLI: `burrow project instructions set Website "..."`.
- **Documents:** the documents Burrow keeps current in this project. **Standard set** is README.md plus PRD, TRD, app flow, decisions log and build notes under `docs/`; **Custom list** is your own list, one `path: what it holds` per line; **None** means Burrow manages no documents here, for example when the project's instructions already name them. Burrow creates missing documents and updates them as part of each change, in this project only. New projects start with the choice under **Settings → Custom instructions → Documents for new projects**. On iOS: project page → **Documents**. CLI: `burrow project documents get Website`, `burrow project documents standard|off Website`, `burrow project documents custom Website --file docs.txt`, and `burrow project documents default standard|off`.
- **Sharing:** enter a person's email, choose **All project chats, including future chats** or **Only selected chats**, and choose **Share**. They must already have an account on the server. Only the project owner can manage sharing. CLI: `burrow project share Website ann@example.com --all`. See [Project sharing](PROJECT_SHARING.md).
- **Workspace:** the project's folder and status.
- **Danger zone → Archive project:** stops new chats and map edits; nothing is deleted. **Restore project** brings it back. CLI: `burrow project archive` and `burrow project restore`.

## Artifacts and knowledge

### Artifacts

Artifacts are editable whiteboards, sheets and dashboards that you and Burrow work on together.

- Burrow creates them in a chat when you ask ("make a sheet of these expenses"). They show in the chat's **Artifacts** panel.
- To create one yourself, go to **Library → Artifacts**, choose the kind and **Create**. It stays private until you add members.
- Each artifact has a version history, so you can restore an earlier version.

CLI: `burrow artifact create whiteboard "Trip plan"`, `burrow artifact list`, `burrow artifact history`.

### Knowledge bases

A knowledge base is a set of documents Burrow can search and cite.

1. Go to **Library → Knowledge** and create a **New knowledge base**.
2. Choose **Upload documents**, or **Add existing file** for files you already uploaded.
3. Use it by attaching it to a message, or pin it to a chat (the chat's **Knowledge** panel) or a project (the project's **Knowledge** tab).

Knowledge bases can be shared read-only with other people. CLI: `burrow knowledge create --name notes`, `burrow file upload notes.md --knowledge notes`, `burrow knowledge share`.

## Automations

An automation is a prompt Burrow runs on a schedule, such as a morning summary.

### Create one

1. Open **Automations** and choose **Add automation**.
2. Fill in:
   - **Name**.
   - **Schedule:** **Daily**, **Weekly**, **Interval**, **Once**, or **Cron** under **Advanced schedule**. Burrow shows the next run times as you type.
   - **Time zone**.
   - **What should Burrow do?**: the prompt, for example "Check the weather and tell me if I need a jacket."
   - **Notify me:** results go to **Notifications** and, if your server supports it, your phone.
   - **Work limits** (optional): **Max steps**, **Max tokens** and **Max seconds** per run.
3. Choose **Add automation**.

CLI:

```sh
burrow automation create --name "Morning brief" --kind cron --expr "0 7 * * *" \
  --tz Europe/Berlin --prompt "Summarize my unread notifications"
```

### Run, review and stop

- **Run now** runs it immediately. CLI: `burrow automation run "Morning brief"`.
- **Recent runs** on an automation, and the **History** view, show each run's result, tokens and time. CLI: `burrow automation runs "Morning brief"`.
- The **On** switch turns one automation off without deleting it. CLI: `burrow automation disable` and `enable`.
- **Pause my automations** pauses all of your background work; **Resume my automations** restarts it. CLI: `burrow automation pause` and `resume`.
- **Stop everything** stops every running reply on your account, chats included, and your sandbox. CLI: `burrow automation stop-all`.
- **Delete automation** removes it.

### Notifications

The bell in Chats collects automation results, approvals that need you, and other notices. Open an item to jump to its chat. On iPhone, turn on phone notifications under **Settings → Notifications**, and use **Send a test notification** to check them. CLI: `burrow notification list --unread true` and `burrow notification read-all`. Notifications can also go to WhatsApp (below).

## WhatsApp

You can get your notifications on WhatsApp and talk to Burrow from your phone by message.

**Read this first.**
- Burrow uses WhatsApp's **linked-device** feature, the same thing WhatsApp Web and WhatsApp on a computer use. Burrow shows up on the phone under **Linked devices**.
- It is **free**. It is **not an official WhatsApp business integration**. WhatsApp may restrict or ban numbers that behave like bots (lots of messages, messages to strangers). Burrow only ever writes to your own verified numbers and keeps a slow pace, but the risk is WhatsApp's call. A spare number is the safest choice.
- The phone with the linked number must **stay registered with WhatsApp** and **come online at least every 14 days or so**, or WhatsApp signs linked devices out and you have to link again.
- **Only your own verified number can give Burrow instructions.** Messages from anyone else, and from groups, are ignored: they are not stored, never reach the assistant and are never answered.

**Link a number.** Open **Settings → WhatsApp** (web or iPhone) or run `burrow whatsapp link`.
- *With a QR code:* Burrow shows a QR code. On the phone: WhatsApp → **Settings → Linked devices → Link a device**, then scan it. On the web it appears on the page; in the CLI it is drawn in the terminal.
- *With a code:* choose **Link with a phone number instead** and enter the number to link (with country code), or run `burrow whatsapp link --code +965…`. Burrow shows an 8-character code. On that phone: **Linked devices → Link a device → Link with phone number instead**, and type it.

**No spare phone? Use a Burrow phone.** If the server offers it, **Settings → WhatsApp → Burrow phone → Set up a phone** starts an Android phone for your account with the official WhatsApp app (a minute or two). Its screen appears in Burrow: click or tap the picture to tap the phone, type in the box under it, and use Back, Home, Enter, Delete and the scroll buttons.
1. Tap **OK** on WhatsApp's notice, then **Agree and continue**.
2. Enter your dedicated number and tap **Next**. WhatsApp sends an SMS code to that number: type it yourself.
3. Finish WhatsApp's setup (your name; backups can be skipped).
4. Link Burrow with **Link with a phone number instead** above, using the same number. On the Burrow phone: **⋮ → Linked devices → Link a device → Link with phone number instead**, and type the code (on iPhone it shows at the top of the phone screen).

The phone sleeps when you're not using it and Burrow wakes it about once a week, so WhatsApp keeps the link. **Delete phone** removes it and the WhatsApp registration on it. CLI: `burrow whatsapp phone setup`, `screen -o screen.png`, `tap X Y`, `type TEXT`, `key back`, `sleep`, `delete`.

**Verify your own number.** Under **Your number**, add your personal WhatsApp number (a different number from the linked one). Burrow sends it a 6-digit code from the linked number. Reply to that message with the code, or type it in Settings. CLI: `burrow whatsapp owner add +965…`, then `burrow whatsapp owner verify +965… 123456`. You can have up to three verified numbers. **Remove** a number to stop it giving instructions.

**What Burrow sends.** Switch notifications on or off, and choose kinds: finished jobs, failed jobs, notices, Ship updates, imports and skill suggestions (all on to begin with). **Replies to your WhatsApp messages** sends the assistant's answer back when you started the chat from WhatsApp. **Send a test message** checks it all works. Burrow waits at least a second or so between messages and sends at most about 120 an hour.

**Chatting from WhatsApp.** Write to the linked number from your verified number.
- A plain message goes to your *current chat*. The first one starts a chat called "WhatsApp". Replies are split into parts if they are long; if the assistant made an artifact or file, you get a note to open it in Burrow.
- Reply to (quote) one of Burrow's messages to continue that message's chat.
- Commands: `/projects` lists projects, `/chats [project]` lists recent chats with numbers, `/use 2` (or `/use name`) switches the current chat, `/new [project] text` starts a new chat, `/status` shows where you are, `/help` lists them.
- Voice notes and pictures aren't supported yet; Burrow tells you so. Type instead.
- If a reply is still being written, wait for it or start another chat with `/new`.

**Unlink.** **Unlink WhatsApp** in Settings, or `burrow whatsapp unlink`, removes Burrow from the phone's linked devices and deletes the saved sign-in. Your chats stay. You can also remove it from the phone (**Linked devices**); Burrow then shows "removed from WhatsApp" and you can link again.

For admins: the server needs its secrets key (`HARNESS_SECRETS_KEY_FILE`) to keep the WhatsApp sign-in sealed; without it, Settings says WhatsApp isn't available.

## Memory

Burrow remembers facts about you and learns skills, so you don't have to repeat yourself. Memory is private to your account.

### Long chats

When a chat gets long, Burrow summarises the earlier part into key points on its own and carries on from the summary, so the model keeps working. Your messages stay in the chat; only what the model reads is shortened, and the chat tells you when it happened. While summarising, Burrow also keeps details that don't matter to this chat but will later (decisions, names, numbers) as memories. In a project chat they become **project memories**, used only in that project's chats; elsewhere they go to your memory. They show under **What Burrow remembers** marked *Project memory* and *Kept while summarising a long chat*, and you can archive or remove them like any other memory. Choose when this happens in **Settings → Long chats**: at 50% to 90% of the model's context, or the server's default. Turn off **Save details for later to memory** to only summarise. **CLI:** `burrow memory options set --compact-at 70 --compact-memories true` (`--compact-at default` to reset).

The **Memory** page has:

| Section | What it is |
|---|---|
| **To review** (when something waits) | Things Burrow wants to remember from outside content, such as a web page or connector. **Approve** or **Reject** each one. |
| **What Burrow remembers** | Facts about you, your work and preferences. Open one to **Archive** it, **Remove (undoable)** it, or **Permanently forget** it. |
| **Recently learned** | What was saved from your chats, with undo. |
| **My skills** | Step-by-step procedures you added or Burrow learned. Every change is versioned and can be rolled back. **New skill** adds one, or import a `SKILL.md`. |
| **Tool groups** | Skills for one tool, such as Stripe or Twilio, kept together. Turn a group off to keep its skills out of chats, then **Choose projects** to use them only where that tool belongs. |
| **Skill library** | Ready-made skills to add and customize. |
| **Quick notes** | Things you jotted down to deal with later; file them into a goal or into memory. |
| **Learning options** | **Use memory and skills**, **Learn in the background**, **Save without asking**, the weekly **Curator** that merges duplicates, and **Tidy up now**. |

You can also tell Burrow in a chat: "Remember that I prefer metric units" or "Forget my old address".

### Tool groups

**Group skills by tool** sorts skills made for one tool (Stripe, Twilio, Django, Azure …) into groups. A group can be **on everywhere**, or off with a list of projects it's on for. Skills in a group that's off stay out of every other chat, which keeps chats focused. When a chat in a project mentions a tool whose group is off there, Burrow suggests turning it on for that project; the suggestion shows under **Tool groups → Suggested** and as a notification. **Turn on** adds the project; **Dismiss** stops that suggestion for good. Skills not tied to one tool stay on everywhere. CLI: `burrow skill groups list`, `burrow skill groups auto`, `burrow skill groups off stripe --projects ID`, `burrow skill groups on stripe`, `burrow skill groups suggestions`, `burrow skill groups accept ID`, `burrow skill set-group NAME stripe`.

To move a memory into a project (or back to everywhere), open it and change **Used in**. CLI: `burrow memory move ID --project PROJECT_ID` or `--global`.

CLI: `burrow memory list --query coffee`, `burrow memory review list`, `burrow memory review approve ID`, `burrow memory options get`, `burrow skill list`, `burrow skill catalog pdf`, `burrow skill install NAME`, `burrow note add --text "Call the plumber on Monday"`. `burrow memory forget` deletes a memory permanently; `remove` can be undone with `restore`.

### Add from a post (Share to Burrow)

Share a post from Instagram, X, Reddit, YouTube, TikTok, GitHub or any page: on iPhone use **Send to Burrow** in the share sheet; on the web choose **New → Add from a post** or paste the link into a chat. Burrow reads the post, finds the skills, MCP servers and connectors it mentions, checks each for anything unsafe and suggests where it fits.

For reels and videos, Burrow also watches the video in your workspace: it transcribes the speech and reads the text on screen. If the post links to no tool but teaches something, such as a design rule or a coding practice, Burrow writes a skill from it. Choose **Read the skill** to see the whole skill before you add it.

Choose **All projects** to use a skill everywhere, or **Only project: …** to keep it to one project. Nothing is added until you choose.

Not ready to use a skill yet? Tap **Save for later**. Burrow keeps it in your Library as an archived skill, so no chat uses it, and the import shows **Saved for later**. When you want it, open your Library skills, turn on **Show archived** (on the web, look under **Archived**), open the skill and tap **Restore**. It then works in every chat. You can also do it from the import: a skill you saved shows **Use in every chat**, and one you already added shows **Save for later instead**.

Dismissed something by mistake? Open the import: dismissed items are listed at the bottom under **Dismissed**, each with **Bring back**.

You can leave while Burrow works. When the import is done, or needs the post's text, you get a notification; tap it to open the import. To see every import and how far each has got, open **Settings → Imports** on iPhone (the number shows how many are still running or waiting for you). It is also in the books menu at the top of the chat list, and in the sidebar on iPad. On the web, open **Settings → Imports**.

CLI: `burrow import URL`, `burrow import show ID`, `burrow import stage ID 1 --to all`.

## Integrations

Integrations (connectors) let Burrow use other apps and services, such as Linear, Notion or Sentry.

### Add one

1. Open **Integrations → Add integration**.
2. Pick a service (search, or browse by group: Development, Mobile apps, Design, Work and projects, Data and cloud, Payments, AI and media, Docs and search). If it uses an account, sign in on the page that opens and return to Burrow. If it uses an API key, paste the key when asked; it's stored encrypted and only sent to that service.
3. It appears under **Connected**, where you can turn it off, refresh it or remove it.

About 45 services are in the list, including GitHub, GitLab, Vercel, Supabase, Cloudflare, Postman, Figma, Canva, Notion, Linear, Jira, Stripe and PayPal. The ones under **Docs and search** need no account. Some services (Slack, Asana, HubSpot, Box) only let apps they approved in advance sign in, so they can't be added this way yet.

**More than one account.** Once a service is added, its card shows **Add another account**. Give the account a short name (such as *work*); it's added as its own connector (`github_work`) with its own key or sign-in, and Burrow can use each account's tools separately. CLI: `burrow connector add --from-catalog github --name github_work --secret GITHUB_WORK_API_KEY`.

**GitHub.** Add **GitHub** from **Development** with a personal access token. Burrow can then read and work with your repositories, issues and pull requests in chats. To publish a pull request from a project, Burrow uses `gh` in your workspace (see /ship).

Admins can add an integration for everyone. CLI: `burrow connector catalog` (add a word to search, such as `burrow connector catalog design`), `burrow connector add --from-catalog linear`, then `burrow connector signin linear`. For a service that uses a key: `burrow secret set GITHUB_API_KEY --host api.githubcopilot.com`, then `burrow connector add --from-catalog github --secret GITHUB_API_KEY`. To use your own server: `burrow connector add --name docs --url https://mcp.example.com/mcp --header "Authorization=Bearer {{secret:DOCS_KEY}}"` after saving the key with `burrow secret set DOCS_KEY --host mcp.example.com`.

If adding an integration fails with "secrets are not enabled" or a message about `HARNESS_PUBLIC_URL`, ask your admin; the server needs both set.

### Approvals and questions

Burrow asks before a connector does anything sensitive. Waiting items show under **Integrations → Approvals** and in **Notifications**: approve or deny each one. **Questions from connectors** lists details a connector needs from you. CLI: `burrow approval list`, `burrow approval approve ID`, `burrow approval deny ID`, `burrow connector question`.

### Activity

- **Background tasks:** long-running work connectors are doing. CLI: `burrow connector task`.
- **Shared files:** files connectors gave you or you imported. You can attach them to a chat.
- **Skills from connectors:** instructions that come with a connector.

### Advanced

- **Network rules:** which websites your sandbox may reach (servers with sandboxes only). CLI: `burrow sandbox`.
- **Secrets:** API keys that connectors and your sandbox can use, each limited to the hosts you choose. Values are never shown again. CLI: `burrow secret list`, `burrow secret set NAME --host api.example.com`.

## Settings

| Setting | Web | iPhone | CLI |
|---|---|---|---|
| Custom instructions for every chat | **Settings → Custom instructions** | **Settings → Custom instructions** | `burrow account instructions set "Keep answers short."` |
| Advisor: a second opinion from another model | **Settings → Advisor** | **Settings → Advisor** | `burrow advisor` |
| Cloud APIs: your own OpenRouter, OpenAI, Anthropic, Google or Groq keys | **Settings → Cloud APIs** | **Settings → Cloud APIs** | `burrow api` |
| Roles: named jobs with their own models and instructions | **Settings → Roles** | **Settings → Roles** | `burrow roles` |
| Sign in to Claude, Codex or Kimi; add more accounts | **Settings → Subscriptions** | **Settings → Subscriptions** | `burrow provider status`, `burrow provider add-account claude work` |
| Saved prompts and presets | **Settings → Prompts**, **Presets** | – | `burrow prompt`, `burrow preset` |
| Name, email, role, Google sign-in | **Settings → Account** | – | `burrow account get` |
| Change password | **Settings → Account → Change password** | – | `burrow account password` |
| Signed-in devices | **Settings → Signed-in devices → Sign out** | **Settings → Signed-in devices** | `burrow device list`, `burrow device revoke DEVICE` |
| Phone notifications | – | **Settings → Notifications** | – |
| WhatsApp: link a number, verify yours, choose notifications | **Settings → WhatsApp** | **Settings → WhatsApp** | `burrow whatsapp` |
| Server address and connection | – | **Settings → Server connection** | `burrow login` |
| Sign out | **Settings → Sign out** | **Settings → Sign out** | `burrow logout` |
| Delete your account | **Settings → Delete account** | **Settings → Delete account** | `burrow account delete` |

Changing your password signs out your other devices. Deleting your account permanently removes your chats, projects, memories, skills, automations, connected accounts, saved keys, sandbox and devices from the server right away, and can't be undone. You confirm it with your password.

## Send feedback

Tell your server's admins what to fix or improve, pointing at the exact spot.

**Web.** Click **Feedback** at the bottom of the left rail (on a phone, the small tab on the right edge of the screen). A small chat panel opens:

1. Type what should change.
2. Optional: click **Point at something**. As you move the pointer, the part of the page under it is outlined with a label naming it. Click to choose it; it shows as **Section: …** in the panel (**×** removes it). Press **Esc** or **Cancel** to stop pointing.
3. Optional: click **Attach picture**, or paste a screenshot into the message box. Up to 6 pictures.
4. Click **Send** (or press Ctrl+Enter / Cmd+Enter).

The **Sent** tab lists what you sent, whether an admin has seen or resolved it, and their note.

**iPhone.** Shake your phone on any screen, or use **Settings → Send feedback**. Burrow takes a screenshot of the screen you were on; keep it or switch off **Attach this screenshot**, type your message, add photos if you like, and tap **Send**. **Settings → Your feedback** shows what you sent and the admin's replies.

**CLI.**

```sh
burrow feedback send "The model picker is cut off on small screens" --page "/#/chats" --image shot.png
burrow feedback mine
```

## Admin tasks

Admins see an **Admin** group in **Settings**.

| Task | Web | CLI |
|---|---|---|
| Add a person | **Settings → Users → Add user**. Choose **Generate** or **Type one** for the password. Leave **Must change password at next sign-in** ticked unless the account is for a demo reviewer. | `burrow admin user add ann@example.com --name Ann` |
| Reset a password | **Settings → Users → Reset password** (signs them out) | `burrow admin user reset-password ann@example.com` |
| Make someone an admin | **Settings → Users → Edit** | `burrow admin user set-role ann@example.com admin` |
| Disable or enable an account | **Settings → Users → Disable** / **Enable** | `burrow admin user disable ann@example.com` |
| Delete an account, its chats and sandbox | **Settings → Users → Delete** | `burrow admin user delete ann@example.com` |
| Invite code | **Settings → Invite someone** | `burrow admin invite create --email ann@example.com --days 3` |
| Pause, resume or stop everyone's automations | **Settings → Automations for everyone** | `burrow admin automation pause` |
| Usage (people, chats, messages, tokens) | **Settings → Usage** | `burrow admin stats --days 7` |
| Groups for sharing | **Settings → Groups** | `burrow admin group list --all` |
| Google sign-in policy | **Settings → Sign-in options** | `burrow admin auth get` |
| Allow or block cloud APIs (people's own API keys) | **Settings → Models → Allow cloud APIs** | `burrow admin cloud-apis off` |
| Audit log of admin and sharing actions | **Settings → Audit log** | `burrow admin audit list` |
| Read feedback people sent, mark it seen or resolved, add a note they see | **Settings → Feedback** | `burrow admin feedback list --status new` |

On iPhone, **Settings → Admin** has **Users**, **Invite someone**, **Automations for everyone**, **Audit log** and **Feedback**.

### Reading feedback

**Settings → Feedback** lists feedback newest first: who sent it, when, from which page or screen, the message, the section they pointed at (its CSS selector, its text, and the HTML snippet shown as plain text) and picture thumbnails (click one to open it full size). **Open** the page link to see the same page. Use **Mark seen**, **Resolve** or **Reopen**, and **Save note** to reply; the author sees the status and note under **Sent**.

To work through feedback in a coding session, read it all from a terminal:

```sh
burrow admin feedback list --status new --full --save-images ./feedback-shots
burrow admin feedback show 3dc3371f --save-images ./feedback-shots
burrow admin feedback set 3dc3371f --status resolved --note "Fixed in today's update"
burrow admin feedback list --json
```

`--full` prints each item with its section and picture file names; `--save-images` downloads the pictures into the folder.

Server setup, backups and upgrades are in [Self-hosting](SELF_HOSTING.md).

## CLI cheat sheet

Run `burrow --help` for the full list and `burrow <command> --help` for options and examples. Add `--json` to any command for machine-readable output. Where a command takes a chat, project or automation, you can give its ID, a unique ID prefix, or its name.

### Start

```sh
burrow login                                  # sign in (asks for server and connection)
burrow check                                  # test the connection
burrow whoami                                 # account and server
burrow                                        # interactive workspace; type / for commands
burrow logout
```

### Chats

```sh
burrow chat "Explain this error"              # new chat, stream the reply
burrow chat -c "And in Python?"               # continue the last chat
burrow chat --conv "Trip plan" "Add a day"    # continue a chat by title, ID or prefix
burrow chat --mode plan --project Website "Plan the redesign"
burrow chat --attach report.pdf "Summarize the findings"
git diff | burrow chat Review this diff
burrow chat list -s invoice                   # search
burrow chat get CHAT                          # print or export a chat
burrow chat pin CHAT
burrow chat archive CHAT
burrow chat share CHAT --yes
burrow chat stop                              # stop the running reply
burrow model list
burrow model use MODEL
```

### Projects and library

```sh
burrow project list
burrow project create Website
burrow project instructions set Website "Answer in British English."
burrow project share Website ann@example.com --all
burrow artifact create sheet "Budget"
burrow knowledge create --name notes
burrow file upload notes.md --knowledge notes
```

### Automations and notifications

```sh
burrow automation list
burrow automation create --name "Morning brief" --kind cron --expr "0 7 * * *" \
  --tz Europe/Berlin --prompt "Summarize my unread notifications"
burrow automation run "Morning brief"
burrow automation runs "Morning brief"
burrow automation pause                       # all your background work
burrow notification list --unread true
burrow activity recap                         # this month compared with the last
burrow whatsapp link                          # or: --code +965… for an 8-character code
burrow whatsapp owner add +965…               # then reply with the code, or:
burrow whatsapp owner verify +965… 123456
burrow whatsapp settings --kind notice=off --replies on
burrow whatsapp status
```

### Memory and skills

```sh
burrow memory list --query coffee
burrow memory review list
burrow memory review approve ID
burrow memory options get
burrow skill catalog pdf
burrow skill install NAME
burrow note add --text "Call the plumber on Monday"
```

### Integrations

```sh
burrow connector catalog
burrow connector add --from-catalog linear
burrow connector signin linear
burrow approval list
burrow approval approve ID
burrow secret set GITHUB_TOKEN --host api.github.com
```

### Account and admin

```sh
burrow account instructions set "Keep answers short."
burrow account password
burrow device list
burrow admin user list
burrow admin user add ann@example.com --name Ann
burrow admin invite create --email ann@example.com --days 3
burrow admin stats --days 7
burrow feedback send "The send button is hard to find"
burrow admin feedback list --status new --full
```

### Coding agent on your computer

`burrow agent` runs a coding agent whose tools work in a folder on your computer, while you watch, steer and approve from the Burrow app:

```sh
burrow agent ~/code/site -p "Fix the failing test"
```

By default, edits and commands ask for approval; `--mode edits` lets edits run without asking.

Exit codes: `0` ok, `1` failed, `2` usage, `3` not signed in, `4` not found, `5` permission, `6` network or server.
