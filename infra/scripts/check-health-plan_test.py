import importlib.util
import unittest
from pathlib import Path

spec = importlib.util.spec_from_file_location("guard", Path(__file__).with_name("check-health-plan.py"))
guard = importlib.util.module_from_spec(spec)
spec.loader.exec_module(guard)

def resource(kind, after, actions=None):
    return {"address": kind + ".test", "type": kind, "change": {"actions": actions or ["update"], "after": after}}

class PlanBoundaryTests(unittest.TestCase):
    def test_rejects_deletion_other_projects_and_gke(self):
        for value in [resource("google_sql_database", {"project": "claritas"}),
                      resource("google_sql_user", {}, ["delete", "create"]),
                      resource("google_container_cluster", {"project": guard.PROJECT})]:
            self.assertTrue(guard.check({"resource_changes": [value]}))

    def test_rejects_capacity_growth_and_changed_budget_scope(self):
        for value in [resource("google_sql_database_instance", {"settings": [{"tier": "db-custom-2-4096"}]}),
                      resource("google_cloud_run_v2_service", {"template": [{"scaling": [{"max_instance_count": 2}]}]}),
                      resource("google_billing_budget", {"budget_filter": [{"projects": ["projects/other"]}]})]:
            self.assertTrue(guard.check({"resource_changes": [value]}))

    def test_identity_has_its_own_bounded_service_but_not_an_extra_sql_instance(self):
        identity = resource("google_cloud_run_v2_service", {"name":"robur-identity","template":[{"scaling":[{"min_instance_count":0,"max_instance_count":1}],"containers":[
            {"name":"keycloak","resources":[{"limits":{"cpu":"1","memory":"1Gi"}}]},
            {"name":"cloudsql","image":"gcr.io/cloud-sql-connectors/cloud-sql-proxy:2.18.2","resources":[{"limits":{"cpu":"0.1","memory":"128Mi"}}]}]}]})
        identity["address"] = "google_cloud_run_v2_service.identity"
        self.assertEqual(guard.check({"resource_changes":[identity]}),[])
        identity["change"]["after"]["template"][0]["scaling"][0]["min_instance_count"] = 1
        self.assertTrue(guard.check({"resource_changes":[identity]}))
        self.assertTrue(guard.check({"resource_changes":[resource("google_sql_database_instance",{}),resource("google_sql_database_instance",{})]}))

    def test_normalized_https_forwarding_port(self):
        for port in ["443", "443-443"]:
            self.assertEqual(guard.check({"resource_changes":[resource("google_compute_global_forwarding_rule", {"name":"robur-app-https", "port_range":port})]}), [])
        self.assertTrue(guard.check({"resource_changes":[resource("google_compute_global_forwarding_rule", {"name":"robur-app-https", "port_range":"80-443"})]}))

    def test_accepts_project_budget_and_unchanged_runtime_identity(self):
        self.assertEqual(guard.check({"resource_changes": [
            resource("google_service_account", {"project": guard.PROJECT}, ["no-op"]),
            resource("google_secret_manager_secret_version", {"project": None, "secret": "projects/" + guard.NUMBER + "/secrets/robur-health-db-runtime"}, ["no-op"]),
            resource("google_billing_budget", {"budget_filter": [{"projects": ["projects/" + guard.NUMBER]}],
                "amount": [{"specified_amount": [{"currency_code": "SEK", "units": "200"}]}]})]}), [])

    def test_scheduled_compute_is_limited_to_the_briefing(self):
        value = resource("google_cloud_scheduler_job", {"name":"robur-health-briefing", "schedule":"*/15 * * * *", "region":"europe-west2"})
        self.assertEqual(guard.check({"resource_changes":[value]}), [])
        value["change"]["after"]["schedule"] = "* * * * *"
        self.assertTrue(guard.check({"resource_changes":[value]}))

if __name__ == "__main__":
    unittest.main()
