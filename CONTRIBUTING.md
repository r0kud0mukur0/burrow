# Contributing to Burrow

Fork this repository, create a branch, and open a pull request targeting `main`.
Describe the change and the checks you ran. Anyone can propose a change; only
the repository owner, **@r0kud0mukur0**, merges pull requests into `main`.

`main` requires a pull request and passing **Public checks**, including for the
owner. Direct pushes, force pushes and deletion are blocked. An additional
ruleset restricts updates to the owner's account through pull requests only.
Other branches are not covered by these rules.

The native clients live in [`ios/`](ios/README.md) and
[`android/`](android/README.md). Keep equivalent mobile behavior consistent on
both platforms and describe any gaps. Never include signing keys, passwords,
provisioning profiles, Firebase configuration or private deployment details.

Merging to `main` automatically deploys the demo after its checks succeed.
Private installations are deployed manually. Store releases require their own
signing, testing and submission process; merging source does not publish an app.
