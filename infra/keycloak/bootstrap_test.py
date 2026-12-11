"""Exercise provisioning decisions without credentials or network access."""
import io
import json
import os
import runpy
import unittest
from pathlib import Path
from unittest.mock import patch

BASE = "https://robur-identity-112122569407.europe-west2.run.app"


class ProvisioningTests(unittest.TestCase):
    def run_bootstrap(self, extra=None, existing=False):
        calls = []

        def response(req, timeout):
            path = req.full_url.removeprefix(BASE)
            body = json.loads(req.data) if req.data and req.headers["Content-type"] == "application/json" else None
            calls.append((req.method, path, body))
            value = None
            if path.endswith("/token"):
                value = {"access_token": "synthetic-token"}
            elif path == "/admin/realms/robur":
                value = {"realm": "robur", "verifyEmail": True, "resetPasswordAllowed": True} if existing else None
            elif path.endswith("/clients?clientId=robur-app"):
                value = [{"id": "existing-client"}] if existing else []
            elif path.endswith("/users?username=robur-bootstrap&exact=true"):
                value = [{"id": "temporary", "username": "robur-bootstrap"}]
            elif path.endswith("/.well-known/openid-configuration"):
                value = {"issuer": BASE + "/realms/robur"}
            elif "/identity-provider/instances/" in path and req.method == "GET":
                alias = path.rsplit("/", 1)[1]
                prior = [body for method, url, body in calls if method in ("PUT", "POST") and body and body.get("alias") == alias]
                value = prior[-1] if prior else None
            return io.BytesIO(json.dumps(value).encode() if value is not None else b"")

        env = {"KEYCLOAK_URL": BASE, "KEYCLOAK_PROVISIONER_SECRET": "synthetic", **(extra or {})}
        with patch.dict(os.environ, env, clear=True), patch("urllib.request.urlopen", side_effect=response):
            runpy.run_path(str(Path(__file__).with_name("bootstrap.py")), run_name="__main__")
        return calls

    def test_existing_users_and_email_settings_survive_redeployment(self):
        calls = self.run_bootstrap(existing=True)
        realm = next(body for method, path, body in calls if method == "PUT" and path == "/admin/realms/robur")
        self.assertEqual(realm["loginTheme"], "robur")
        self.assertNotIn("verifyEmail", realm)
        self.assertNotIn("resetPasswordAllowed", realm)
        self.assertEqual([path for method, path, _ in calls if method == "DELETE"], ["/admin/realms/master/users/temporary"])
        client = next(body for method, path, body in calls if method == "PUT" and "/clients/" in path)
        self.assertEqual(client["attributes"]["pkce.code.challenge.method"], "S256")
        self.assertFalse(client["directAccessGrantsEnabled"])
        self.assertEqual(client["redirectUris"], ["https://robur-health-ydne76eqcq-nw.a.run.app/api/auth/oidc/callback", "https://app.robur.fit/api/auth/oidc/callback"])

    def test_no_incomplete_or_unconfigured_brokers_are_enabled(self):
        calls = self.run_bootstrap()
        self.assertFalse(any("identity-provider" in path for _, path, _ in calls))
        with self.assertRaisesRegex(SystemExit, "all four Apple"):
            self.run_bootstrap({"KEYCLOAK_APPLE_CLIENT_ID": "synthetic"})

    def test_apple_extension_receives_signing_key_and_smtp_enables_recovery(self):
        calls = self.run_bootstrap({"KEYCLOAK_APPLE_CLIENT_ID": "service", "KEYCLOAK_APPLE_TEAM_ID": "team",
            "KEYCLOAK_APPLE_KEY_ID": "key", "KEYCLOAK_APPLE_PRIVATE_KEY": "synthetic-private-key",
            **{"KEYCLOAK_SMTP_" + key: "synthetic" for key in ("HOST", "PORT", "FROM", "USER", "PASSWORD")}})
        provider = next(body for method, path, body in calls if method == "POST" and path.endswith("identity-provider/instances"))
        self.assertEqual(provider["config"]["clientSecret"], "synthetic-private-key")
        self.assertEqual(provider["displayName"], "Continue with Apple")
        realm = next(body for method, path, body in calls if method == "PUT" and path == "/admin/realms/robur")
        self.assertTrue(realm["verifyEmail"])
        self.assertTrue(realm["resetPasswordAllowed"])

    def test_rejects_another_identity_server(self):
        with self.assertRaisesRegex(SystemExit, "non-Robur"):
            self.run_bootstrap({"KEYCLOAK_URL": "https://claritas.example"})


if __name__ == "__main__":
    unittest.main()
