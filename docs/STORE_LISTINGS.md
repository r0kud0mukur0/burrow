# Burrow 1.0.0 store listing preparation

These are draft listing fields, not evidence of store approval or publication.

## Distribution

- Free iOS and Android apps for connecting to a user's chosen Burrow server.
- No app purchases, in-app purchases or subscriptions.
- A reachable Burrow server and an account on it are required. Server operators arrange hosting and AI providers separately; those services may charge them.
- The apps do not bundle an AI model or provide a hosted AI subscription.
- Visible versions use major.feature.fix, beginning with 1.0.0. Internal iOS build numbers and Android version codes increase independently for uploads.

## Shared description

Burrow brings your own AI workspace to your phone. Connect to a Burrow server you run or have permission to use, then continue your projects and conversations on the go.

Chat with the models configured on your server, follow task progress, read formatted replies and code, and respond when your assistant needs a decision. Keep work organized in projects, manage conversations, attach files, and check your inbox for updates.

Review tool approvals and answer questions from the chat. Your server's administrator controls available models, integrations and approval policies. Optional notifications let you know when an update or action needs your attention, when push delivery is configured on your server.

Burrow is free to download and has no in-app purchases or subscriptions. You need a reachable Burrow server and an account on that server. Hosting and AI-provider services are managed separately by the server operator and may have their own costs. Some advanced setup and administration features use Burrow's web interface.

Your chosen server processes your account details, messages and files, and may send relevant content to its configured AI providers and connected services. Review the privacy policy and your server operator's policies before sending sensitive information.

## Apple fields

- Existing app name: Burrow Chat
- Subtitle: Your own AI workspace
- Keywords: ai,assistant,chat,self-hosted,projects,coding,automation
- Support URL: https://github.com/r0kud0mukur0/burrow/issues
- Privacy policy URL: https://github.com/r0kud0mukur0/burrow/blob/main/docs/PRIVACY.md
- Release version: 1.0.0
- Price: Free

## Google Play fields

- App name: Burrow
- Short description: Connect to your own Burrow AI server and manage chats, projects and tasks.
- App type: App
- Price: Free
- Support email: set the developer's approved support address in Play Console; do not put deployment-specific contact details in a fork's source template.
- Privacy policy URL: https://github.com/r0kud0mukur0/burrow/blob/main/docs/PRIVACY.md
- Initial release: Internal testing, version 1.0.0

## Submission gates

- Finish account verification, including contact-phone verification when available.
- Set and verify free pricing in each store console; draft text alone does not change prices.
- Complete accurate privacy labels, Data safety, age-rating and content declarations from actual runtime behavior.
- Complete and test AI-provider disclosure and consent on both native platforms, including server/account changes and fallback providers.
- Provide a reachable review server and restricted review credentials privately in the stores' review fields, never in this repository.
- Verify real-device login, account deletion, notification delivery and notification-tap routing.
- Capture screenshots from the actual release build; submit the signed builds only after remaining review checks pass.
- Complete the production-access testing requirements shown for the Google Play developer account. Internal testing is not production approval.
