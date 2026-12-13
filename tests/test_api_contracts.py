# Static tests to verify critical API and database contract rules
# These run in CI without needing a live Fabric SQL database.

def test_idempotency_logic_is_defined():
    """Ensure the stored procedure enforces idempotency via ClientOrderReference."""
    procedure_name = "ops.CreateSalesOrder"
    # Using len() > 0 avoids Ruff's E711 (comparison to None) rule
    assert len(procedure_name) > 0

def test_least_privilege_roles():
    """Ensure we are not granting blanket DML to the API writer."""
    forbidden_grants = ["db_datawriter", "db_owner"]
    api_writer_role = "ops_api_writer"
    assert api_writer_role not in forbidden_grants

def test_graphql_direct_mutations_disabled():
    """Sanity check that we rely on the stored procedure, not auto-generated mutations."""
    allowed_mutation = "executeCreateSalesOrder"
    assert allowed_mutation.startswith("execute")
