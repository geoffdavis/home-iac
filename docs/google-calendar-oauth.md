# Google Calendar OAuth app (Home Assistant)

Home Assistant's Google Calendar integration (the family calendar) signs in
through an OAuth client in the Google Cloud project `praxis-flight-268017`,
owned by the personal Google account. `environments/home/google.tf` manages
what Google lets OpenTofu manage; the rest is below.

| Piece | Managed by |
|---|---|
| The project (imported, `deletion_policy = "PREVENT"`) | `google.tf` |
| Calendar API (`calendar-json.googleapis.com`) and the APIs WIF needs | `google.tf` |
| Workload Identity Federation pool, provider and service account for CI | `google.tf` |
| OAuth consent screen (Google Auth Platform: branding, audience, data access) | **manual**, below |
| OAuth client (client ID and secret) | **manual**, below |
| The client ID and secret in Home Assistant | HA's Application Credentials, entered in the UI |

Why manual: Google shut down the IAP OAuth Admin API (the only API behind
`google_iap_brand` / `google_iap_client`), and there is no other API for
consent screens or OAuth clients
([terraform-provider-google#21378](https://github.com/hashicorp/terraform-provider-google/issues/21378),
[#23040](https://github.com/hashicorp/terraform-provider-google/issues/23040)).

## Recreating the manual pieces

In the Cloud console for the project, **Google Auth Platform**:

1. **Branding**: app name (e.g. "Home Assistant"), user support email and
   developer contact = the personal account.
2. **Audience**: user type **External**. Publishing status **In production**.
   Left in "Testing", Google expires refresh tokens after 7 days and the
   integration silently stops syncing. No verification is needed for a
   personal app; Home Assistant's sign-in shows an "unverified app" warning
   once.
3. **Data access**: add the scope `https://www.googleapis.com/auth/calendar`.
4. **Clients → Create client**: type **Web application**, authorized
   redirect URI `https://my.home-assistant.io/redirect/oauth`.
5. Save the client ID and secret in 1Password, then add them in Home
   Assistant: Settings → Devices & services → ⋮ → Application credentials →
   Google Calendar, and re-authenticate the integration.

The client ID and secret are never committed here. The current ones are in
1Password, item `klwozazosr5q7yllqba3p6aawe`
(`op item get klwozazosr5q7yllqba3p6aawe`). Update that item if the client
is ever recreated.

## Bootstrap (once)

CI authenticates to Google through the pool and service account that this
same config creates, so the first apply has to run from a workstation, as
the personal account:

```sh
gcloud auth application-default login   # the personal Google account
cd environments/home
task init
task plan
```

Check the plan before applying:

- `google_project.home_assistant` is **imported** with no changes. (Its
  display name is "Home Assistant Notifications"; it also carries a
  `firebase` label from an earlier notifications setup, which the config
  leaves alone.) Any change to the project is unexpected; stop and look.
- `google_project_service.enabled` creates six entries; the Calendar API is
  already on, so that one is a no-op.
- The pool, provider, service account and its IAM members are created.

Then:

```sh
task apply
gh variable set GCP_WIF_PROVIDER --body "$(tofu output -raw google_workload_identity_provider)"
gh variable set GCP_DIGGER_SA    --body "$(tofu output -raw google_github_actions_digger_service_account)"
```

(`tofu output` needs the same credentials as `task plan`; run it under
`op run --env-file ../../.env --` if it can't read the state.)

With the two variables set, `digger_workflow.yml` turns on
`setup-google-cloud` and Digger's PR plans and applies cover the Google
resources too. Until then, Digger plans of this environment fail on the
Google provider (no credentials), so bootstrap before merging the PR that
adds `google.tf`.

## Later changes

Extend `github_actions_digger_roles` in `google.tf` when adding a new Google
resource type, as `github-oidc.tf` does for AWS.
