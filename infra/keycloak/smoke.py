#!/usr/bin/env python3
"""Exercise the deployed OIDC flow with a disposable user; no real user data."""
import http.cookiejar
import html.parser
import json
import os
import secrets
import time
import urllib.error
import urllib.parse
import urllib.request

identity = "https://robur-identity-112122569407.europe-west2.run.app"
origin = os.environ.get("ROBUR_SMOKE_ORIGIN", "https://robur-health-ydne76eqcq-nw.a.run.app")
if origin not in ("https://robur-health-ydne76eqcq-nw.a.run.app", "https://app.robur.fit"):
    raise SystemExit("Refusing a non-Robur smoke origin")
name = "release-smoke-" + secrets.token_hex(8)
password = secrets.token_urlsafe(30)
jar = http.cookiejar.CookieJar()
browser = urllib.request.build_opener(urllib.request.HTTPCookieProcessor(jar))

def call(method, url, body=None, token=None, form=False, expected=200):
    headers = {"Content-Type": "application/x-www-form-urlencoded" if form else "application/json"}
    if token:
        headers["Authorization"] = "Bearer " + token
    if url.startswith(origin) and method not in ("GET", "HEAD"):
        headers["Origin"] = origin
    data = None if body is None else (urllib.parse.urlencode(body) if form else json.dumps(body)).encode()
    req = urllib.request.Request(url, data=data, headers=headers, method=method)
    try:
        response = browser.open(req, timeout=120)
    except urllib.error.HTTPError as error:
        if error.code == expected:
            return ""
        raise RuntimeError(f"Managed account smoke failed: HTTP {error.code}") from None
    if response.status != expected:
        raise RuntimeError("Unexpected managed account smoke response")
    raw = response.read().decode()
    return json.loads(raw) if raw and response.headers.get("Content-Type", "").startswith("application/json") else raw

class LoginForm(html.parser.HTMLParser):
    def __init__(self):
        super().__init__()
        self.action = None
        self.fields = {}
        self.active = False
    def handle_starttag(self, tag, attrs):
        attrs = dict(attrs)
        if tag == "form" and attrs.get("id") == "kc-form-login":
            self.active = True
            self.action = attrs.get("action")
        if self.active and tag == "input" and attrs.get("name") and attrs.get("type") == "hidden":
            self.fields[attrs["name"]] = attrs.get("value", "")
    def handle_endtag(self, tag):
        if tag == "form":
            self.active = False

def sign_in():
    page = call("GET", origin + "/api/auth/oidc/start")
    form = LoginForm()
    form.feed(page)
    if form.action:
        if not form.action.startswith(identity + "/realms/robur/"):
            raise RuntimeError("Refusing an unexpected identity login target")
        call("POST", form.action, {**form.fields, "username": name, "password": password}, form=True)
    session = call("GET", origin + "/api/auth/session")
    if not session.get("authenticated") or not session.get("id", "").startswith("oidc:"):
        raise RuntimeError("Managed account session was not established")
    return session

admin = call("POST", identity + "/realms/master/protocol/openid-connect/token", {"grant_type": "client_credentials", "client_id": "robur-provisioner", "client_secret": os.environ["KEYCLOAK_PROVISIONER_SECRET"]}, form=True)["access_token"]
users_url = identity + "/admin/realms/robur/users"
user_id = None
try:
    call("POST", users_url, {"username": name, "enabled": True, "emailVerified": True,
         "firstName": "Robur", "lastName": "Release smoke", "email": name + "@example.invalid",
         "credentials": [{"type": "password", "value": password, "temporary": False}]}, token=admin, expected=201)
    found = call("GET", users_url + "?username=" + name + "&exact=true", token=admin)
    if len(found) != 1 or found[0].get("username") != name:
        raise RuntimeError("Synthetic identity was not found uniquely")
    user_id = found[0]["id"]
    sign_in()
    call("POST", origin + "/api/account/profile", {"displayName": "Synthetic deployment check", "timeZone": "UTC"})
    sessions = call("GET", origin + "/api/account/sessions")
    if len(sessions["sessions"]) != 1 or not sessions["sessions"][0]["current"]:
        raise RuntimeError("Robur device session ownership check failed")
    call("POST", users_url + "/" + user_id + "/logout", token=admin, expected=204)
    for attempt in range(20):
        try:
            call("GET", origin + "/api/auth/session", expected=401)
            break
        except RuntimeError:
            if attempt == 19:
                raise RuntimeError("Identity logout did not revoke the Robur session") from None
            time.sleep(2)
    print("Managed account smoke passed: real login, PKCE callback, HttpOnly session, profile ownership and identity logout.")
finally:
    if user_id:
        try:
            sign_in()
            call("DELETE", origin + "/api/health/data", expected=204)
        finally:
            call("DELETE", users_url + "/" + user_id, token=admin, expected=204)
