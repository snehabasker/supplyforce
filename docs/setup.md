# Setup

## Org

A free Developer Edition org (developer.salesforce.com/signup) includes Agentforce and
Data Cloud. Einstein and Agentforce were on by default in the org used here.

## CLI login (JWT)

In new orgs the Salesforce CLI's built-in connected app is not available, and the browser
login (`sf org login web`) ended in `access_denied`. What works is your own External Client App
with the JWT bearer flow, which needs no browser approval:

1. Make a key pair, kept **outside** the repo (`*.key` is git-ignored anyway):
   `openssl req -x509 -newkey rsa:2048 -sha256 -days 730 -nodes -keyout server.key -out server.crt -subj "/CN=supplyforce-cli"`
2. Setup → External Client App Manager → New: distribution Local; enable OAuth; callback
   `http://localhost:1717/OauthRedirect`; scopes `api`, `web`, `refresh_token offline_access`.
3. Settings tab → Edit → Flow Enablement: **Enable JWT Bearer Flow**, upload `server.crt`.
   Upload it from a folder that is not synced by OneDrive (the file picker can hang otherwise).
4. Policies tab → Edit → Permitted Users: **Admin approved users are pre-authorized**, then add
   the **System Administrator** profile.
5. Log in with the app's Consumer Key:

```powershell
sf org login jwt --client-id <consumer key> --jwt-key-file <path>\server.key `
  --username <org username> --instance-url https://<my-domain>.my.salesforce.com `
  --alias supplyforce-dev --set-default
```

Errors along the way, in the order they were met: `invalid assertion` (JWT flow off or no
certificate), `user hasn't approved this consumer` (Permitted Users still self-authorize),
`user is not admin approved` (profile not added yet).

## Making SupplyGraph reachable

Salesforce calls the API from the cloud, so `localhost` will not do. Point the
`SupplyGraph_API` named credential at a public URL (a tunnel is enough for a demo) and redeploy
it. Before exposing the API, set `SUPPLYGRAPH_API_TOKEN`: its write endpoints (`/api/ask`
spends LLM credits) must not be open to the internet.
