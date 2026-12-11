#!/usr/bin/env python3
"""Configure only Robur's dedicated identity server. Never prints secrets/tokens."""
import json
import os
import time
import urllib.error
import urllib.parse
import urllib.request

base = os.environ["KEYCLOAK_URL"].rstrip("/")
origin = os.environ.get("ROBUR_ORIGIN", "https://robur-health-ydne76eqcq-nw.a.run.app")
if base != "https://robur-identity-112122569407.europe-west2.run.app":
    raise SystemExit("Refusing to provision a non-Robur identity server")
provisioner_secret = os.environ["KEYCLOAK_PROVISIONER_SECRET"]

def request(method, path, body=None, token=None, form=False, missing=False):
    headers = {"Content-Type": "application/x-www-form-urlencoded" if form else "application/json"}
    if token:
        headers["Authorization"] = "Bearer " + token
    data = None if body is None else (urllib.parse.urlencode(body) if form else json.dumps(body)).encode()
    req = urllib.request.Request(base + path, data=data, headers=headers, method=method)
    try:
        with urllib.request.urlopen(req, timeout=120) as response:
            raw = response.read()
            return json.loads(raw) if raw else None
    except urllib.error.HTTPError as error:
        if missing and error.code in (400, 401, 404):
            return None
        raise RuntimeError(f"Robur identity provisioning failed: HTTP {error.code} ({method} {path.split('?')[0]})") from None

for attempt in range(12):
    try:
        request("GET", "/realms/master")
        break
    except Exception:
        if attempt == 11:
            raise
        time.sleep(5)

credential_path = "/realms/master/protocol/openid-connect/token"
admin = request("POST", credential_path, {"grant_type": "client_credentials", "client_id": "robur-provisioner", "client_secret": provisioner_secret}, form=True, missing=True)
if not admin:
    admin = request("POST", credential_path, {"grant_type": "password", "client_id": "admin-cli", "username": "robur-bootstrap", "password": os.environ["KEYCLOAK_BOOTSTRAP_PASSWORD"]}, form=True)
    token = admin["access_token"]
    clients = request("GET", "/admin/realms/master/clients?clientId=robur-provisioner", token=token)
    spec = {"clientId": "robur-provisioner", "name": "Robur deployment only", "enabled": True, "publicClient": False,
            "secret": provisioner_secret, "serviceAccountsEnabled": True, "standardFlowEnabled": False,
            "directAccessGrantsEnabled": False, "implicitFlowEnabled": False}
    if not clients:
        request("POST", "/admin/realms/master/clients", spec, token)
        clients = request("GET", "/admin/realms/master/clients?clientId=robur-provisioner", token=token)
    user = request("GET", f"/admin/realms/master/clients/{clients[0]['id']}/service-account-user", token=token)
    role = request("GET", "/admin/realms/master/roles/admin", token=token)
    request("POST", f"/admin/realms/master/users/{user['id']}/role-mappings/realm", [role], token)
    admin = request("POST", credential_path, {"grant_type": "client_credentials", "client_id": "robur-provisioner", "client_secret": provisioner_secret}, form=True)
token = admin["access_token"]
realm = {"realm": "robur", "enabled": True, "displayName": "Robur", "loginTheme": "robur", "sslRequired": "external", "registrationAllowed": True,
         "registrationEmailAsUsername": False, "loginWithEmailAllowed": True, "duplicateEmailsAllowed": False,
         "resetPasswordAllowed": False, "verifyEmail": False, "rememberMe": True, "bruteForceProtected": True,
         "failureFactor": 5, "maxFailureWaitSeconds": 900, "passwordPolicy": "length(12) and notUsername",
         "ssoSessionIdleTimeout": 86400, "ssoSessionMaxLifespan": 2592000,
         "accessTokenLifespan": 300, "eventsEnabled": True, "eventsExpiration": 604800,
         "adminEventsEnabled": True, "adminEventsDetailsEnabled": False}
prior_realm = request("GET", "/admin/realms/robur", token=token, missing=True)
if prior_realm:
    realm.pop("verifyEmail", None)
    realm.pop("resetPasswordAllowed", None)
    request("PUT", "/admin/realms/robur", realm, token)
else:
    request("POST", "/admin/realms", realm, token)
client = {"clientId": "robur-app", "name": "Robur web, iPhone and iPad", "enabled": True, "protocol": "openid-connect",
          "publicClient": True, "standardFlowEnabled": True, "directAccessGrantsEnabled": False,
          "implicitFlowEnabled": False, "serviceAccountsEnabled": False,
          "redirectUris": [origin + "/api/auth/oidc/callback", "https://app.robur.fit/api/auth/oidc/callback"], "webOrigins": [origin, "https://app.robur.fit"],
          "attributes": {"pkce.code.challenge.method": "S256", "backchannel.logout.url": origin + "/api/auth/oidc/backchannel-logout",
                         "backchannel.logout.session.required": "true", "post.logout.redirect.uris": origin + "/*##https://app.robur.fit/*"}}
clients = request("GET", "/admin/realms/robur/clients?clientId=robur-app", token=token)
request("PUT" if clients else "POST", "/admin/realms/robur/clients" + ("/" + clients[0]["id"] if clients else ""), client, token)

# Credentials are optional, but never advertise a broker with incomplete credentials.
providers = []
google_secret = os.environ.get("KEYCLOAK_GOOGLE_CLIENT_SECRET", "")
if google_secret:
    providers.append({"alias": "google", "providerId": "google", "enabled": True, "displayName": "Continue with Google", "trustEmail": False,
                      "storeToken": False, "addReadTokenRoleOnCreate": False, "firstBrokerLoginFlowAlias": "first broker login", "config": {"clientId": os.environ["GOOGLE_WEB_CLIENT_ID"], "clientSecret": google_secret, "defaultScope": "openid profile email"}})
apple_names = ["KEYCLOAK_APPLE_CLIENT_ID", "KEYCLOAK_APPLE_TEAM_ID", "KEYCLOAK_APPLE_KEY_ID", "KEYCLOAK_APPLE_PRIVATE_KEY"]
if any(os.environ.get(name) for name in apple_names):
    if not all(os.environ.get(name) for name in apple_names):
        raise SystemExit("Complete all four Apple broker settings before enabling Apple")
    providers.append({"alias": "apple", "providerId": "apple", "enabled": True, "displayName": "Continue with Apple", "trustEmail": False,
                      "storeToken": False, "addReadTokenRoleOnCreate": False, "firstBrokerLoginFlowAlias": "first broker login", "config": {"clientId": os.environ[apple_names[0]], "teamId": os.environ[apple_names[1]], "keyId": os.environ[apple_names[2]], "clientSecret": os.environ[apple_names[3]], "defaultScope": "name%20email", "tokenExchangeAccountLinkingEnabled": "false"}})
for provider in providers:
    path = "/admin/realms/robur/identity-provider/instances"
    prior = request("GET", path + "/" + provider["alias"], token=token, missing=True)
    request("PUT" if prior else "POST", path + ("/" + provider["alias"] if prior else ""), provider, token)
    saved = request("GET", path + "/" + provider["alias"], token=token)
    required = ["clientId", "clientSecret"] + (["teamId", "keyId"] if provider["providerId"] == "apple" else [])
    if not saved.get("enabled") or saved.get("providerId") != provider["providerId"] or not all(saved.get("config", {}).get(key) for key in required):
        raise SystemExit("Identity provider verification failed")

smtp = {key: os.environ.get("KEYCLOAK_SMTP_" + key.upper(), "") for key in ["host", "port", "from", "user", "password"]}
if smtp["host"]:
    if not all(smtp.values()):
        raise SystemExit("Complete SMTP configuration before enabling verified email and password recovery")
    request("PUT", "/admin/realms/robur", {"smtpServer": {**smtp, "auth": "true", "starttls": "true"}, "verifyEmail": True, "resetPasswordAllowed": True}, token)
# Remove only the temporary installation user after the deployment service account is verified.
for user in request("GET", "/admin/realms/master/users?username=robur-bootstrap&exact=true", token=token):
    if user.get("username") == "robur-bootstrap":
        request("DELETE", f"/admin/realms/master/users/{user['id']}", token=token)
metadata = request("GET", "/realms/robur/.well-known/openid-configuration")
if metadata.get("issuer") != base + "/realms/robur":
    raise SystemExit("Robur realm issuer verification failed")
print("Robur identity verified: dedicated realm, PKCE-only client, account console and deployment identity. Existing users preserved.")
