# Fabric Operational Sales API

[![CI](https://github.com/kamilsoszka/10_Fabric_Operational_Sales_API/actions/workflows/ci.yml/badge.svg)](https://github.com/kamilsoszka/10_Fabric_Operational_Sales_API/actions/workflows/ci.yml)
[![Microsoft Fabric](https://img.shields.io/badge/Microsoft_Fabric-Translytical-742774?logo=microsoft&logoColor=white)](#architecture)
[![GraphQL](https://img.shields.io/badge/API-GraphQL-E10098?logo=graphql&logoColor=white)](#graphql-api)
[![SQL Database](https://img.shields.io/badge/Database-Fabric_SQL_Database-0078D4?logo=microsoftsqlserver&logoColor=white)](#operational-data-model)
[![License: MIT](https://img.shields.io/badge/License-MIT-yellow.svg)](LICENSE)

A Microsoft Fabric portfolio project demonstrating a secure translytical architecture that combines transactional sales-order processing, automatic OneLake mirroring, read-only analytical access, a controlled GraphQL API, automated GitHub Actions CI, native Git integration, and a Development-to-Test Deployment Pipeline.

## TL;DR

- **Problem:** Uncontrolled OLTP writes from client applications risk duplicate orders, partial commits, and bypassed business rules, while running analytical queries directly against the transactional database degrades OLTP performance.
- **Solution:** Built a translytical architecture in Microsoft Fabric using an idempotent T-SQL stored procedure (`ops.CreateSalesOrder`), a least-privilege GraphQL API (direct table mutations disabled), automatic OneLake mirroring to a read-only SQL analytics endpoint, and GitHub Actions CI (`Pytest` + `Ruff`) gating `Dev -> Test` Deployment Pipeline promotion.
- **Result:** Zero duplicate orders under concurrent retries (10/10 idempotency test + millisecond race-condition protection), 100% atomic transaction rollback on failure, full OLTP/analytical workload isolation, and clean metadata-only `Development -> Test` deployment.

## Business scenario

A sales application must:

- create customer orders through a controlled, idempotent write path
- validate customers, products, quantities, pricing, discounts, and due dates
- protect against duplicate client requests while safely supporting retries
- commit an order header and line atomically
- roll back the complete operation on failure
- expose operational data through a programmatic API
- make operational data available for analytics without directing analytical queries to the transactional workload
- promote database and API definitions from Development to Test without copying Development operational data

## Architecture

```mermaid
flowchart LR
    APP[Client application] --> API[Fabric API for GraphQL]
    API --> PROC[ops.CreateSalesOrder]
    PROC --> DB[(Fabric SQL Database)]
    DB --> MIRROR[Automatic mirroring]
    MIRROR --> OL[(OneLake Delta tables)]
    OL --> ENDPOINT[SQL analytics endpoint]

    GIT[GitHub repository] <--> DEV[Development workspace]
    GIT --> CI[GitHub Actions CI: Pytest + Ruff]
    DEV -->|Deployment Pipeline after CI passes| TEST[Test workspace]
```

## Key Engineering Decisions

| Decision | Rationale & Rejected Alternatives |
| --- | --- |
| **Stored procedure (`ops.CreateSalesOrder`) instead of direct GraphQL mutations** | Guarantees retry-safe idempotency (`ClientOrderReference`), authoritative server-side price capture, business-rule validation, and atomic header+line commits with `TRY/CATCH` rollback. *Rejected:* enabling auto-generated GraphQL `create`/`update`/`delete` mutations on `ops.SalesOrder` and `ops.SalesOrderLine`, which cannot enforce multi-table atomicity, server-side pricing, or idempotency. |
| **Optimistic concurrency control (unique index + `TRY/CATCH`) instead of pessimistic locking** | Supports lock-free fast-path duplicate detection (`SUCCESS_IDEMPOTENT`) while deterministically resolving millisecond-level race conditions (`SUCCESS_IDEMPOTENT_RACE_CONDITION`) by catching SQL duplicate-key errors `2627`/`2601`. *Rejected:* pessimistic locks (`UPDLOCK`/`HOLDLOCK`/`SERIALIZABLE`), which increase lock contention and deadlock risk under concurrent API bursts. |
| **Translytical architecture (Fabric SQL Database + automatic mirroring) instead of traditional ETL** | Eliminates custom ingestion pipelines and batch scheduling by replicating OLTP tables automatically to OneLake, isolating read-only analytical queries on the SQL analytics endpoint. *Rejected:* building and maintaining separate ETL/ELT pipelines (Data Factory or Spark notebooks) to copy transactional tables into a Lakehouse. |
| **Least-privilege API access (`DENY` direct table DML)** | Separates `ops_api_reader` (`SELECT` only) and `ops_api_writer` (`EXECUTE` on `ops.CreateSalesOrder` with explicit `DENY INSERT/UPDATE/DELETE` on operational tables), preventing any API caller from bypassing procedure rules. *Rejected:* granting `db_datawriter` or direct table DML permissions to the API identity. |

## Project evidence

### Development workspace

The Development workspace contains the source-controlled `OperationalSalesApi` API for GraphQL, `OperationalSalesDatabase` SQL database, and its dependent SQL analytics endpoint.

![Fabric Operational Sales API Development workspace](screenshots/01-development-workspace.png)

### Secured GraphQL write surface

The GraphQL schema exposes read queries and the controlled `executeCreateSalesOrder` stored-procedure mutation. Direct create, update, and delete mutations for the operational tables are disabled in the Fabric API configuration.

![GraphQL API with secured mutations](screenshots/02-graphql-secure-mutations.png)

### Successful Development-to-Test deployment

The two-stage Fabric Deployment Pipeline promotes database and GraphQL definitions from Development to Test while environment-specific operational data remains isolated.

![Successful Development-to-Test deployment](screenshots/03-deployment-pipeline-success.png)

## Fabric components

| Component | Purpose |
| --- | --- |
| Fabric SQL Database | Transactional source for reference data and operational orders. |
| `SalesLT` schema | AdventureWorksLT-derived customer and product reference data. |
| `ops` schema | Controlled operational order model. |
| `ops.CreateSalesOrder` | Transactional, fully idempotent write procedure for a single-line order. |
| API for GraphQL | Read queries and the controlled stored-procedure mutation. |
| Automatic mirroring | Replicates supported SQL tables to OneLake. |
| SQL analytics endpoint | Read-only analytical access to mirrored data. |
| GitHub integration | Source control for Fabric-generated database and GraphQL definitions. |
| Deployment Pipeline | Promotes definitions and metadata from Development to Test. |

## Operational data model

### `ops.SalesOrder`

Stores the order header and includes:

- identity primary key `SalesOrderID`
- unique, non-null `ClientOrderReference`
- customer foreign key
- UTC order and modification timestamps
- due date
- controlled order status
- `decimal(19,4)` subtotal

Validated constraints include:

- unique index on `ClientOrderReference`
- foreign key to `SalesLT.Customer`
- `DueDate >= OrderDate`
- `OrderStatus` limited to `Pending`, `Confirmed`, or `Cancelled`
- nonnegative `SubTotal`

### `ops.SalesOrderLine`

Stores one product line and includes:

- identity primary key `SalesOrderLineID`
- foreign keys to `ops.SalesOrder` and `SalesLT.Product`
- positive `smallint` quantity
- captured `decimal(19,4)` unit price
- `decimal(9,4)` discount constrained to the range `0` to `1`
- persisted computed `LineTotal`
- UTC modification timestamp

`LineTotal` is calculated by SQL Database as:

```sql
CONVERT(
    decimal(19, 4),
    OrderQuantity * UnitPrice * (1 - UnitPriceDiscount)
)
```

A unique index on `(SalesOrderID, ProductID)` prevents the same product from appearing more than once in one order.

### `ops.vwSalesOrderDetails`

Provides a joined operational view containing order, customer, company, product, quantity, captured price, discount, and total information.

## Controlled transactional write path

The `ops.CreateSalesOrder` procedure creates a single-line order and implements:

1. required client request identifier validation
2. positive quantity validation
3. discount validation between `0` and `1`
4. due-date validation
5. customer existence validation
6. product existence and sale-availability validation
7. current product-price capture
8. subtotal calculation with fixed-precision decimal types
9. header and line insertion in one transaction
10. rollback through `TRY/CATCH`, `@@TRANCOUNT`, and `RAISERROR` error handling
11. true idempotency using optimistic concurrency
12. return of the created or existing order identifiers, calculated values, and execution result status

### Idempotency and duplicate-request protection

GraphQL mutations are not inherently idempotent per the official GraphQL specification; instead, this project achieves deterministic, retry-safe idempotency at the stored-procedure layer (`ops.CreateSalesOrder`).

`ClientOrderReference` is enforced by a unique database index, and `ops.CreateSalesOrder` implements full repeatable-response idempotency using an optimistic concurrency pattern:

1. **Fast path (`SUCCESS_IDEMPOTENT`):** Before opening the write path, the procedure checks whether an order with the given `ClientOrderReference` already exists. If found, it immediately returns the existing order record and sets the `Result` flag to `SUCCESS_IDEMPOTENT` instead of raising an error.
2. **Concurrent race-condition handling (`SUCCESS_IDEMPOTENT_RACE_CONDITION`):** If two clients submit identical requests within the same millisecond and both pass the initial existence check simultaneously, the unique index enforces data integrity by raising SQL Server duplicate-key error `2627` or `2601`. The procedure's `TRY/CATCH` block intercepts the constraint violation, rolls back the conflicting transaction cleanly, retrieves the committed existing order, and returns it to the caller with the `Result` flag set to `SUCCESS_IDEMPOTENT_RACE_CONDITION`.

This guarantees both zero duplicate orders and safe, deterministic client retries without HTTP 500 errors.

## GraphQL API

The `OperationalSalesApi` item exposes the following read operations:

- `salesOrders`
- `salesOrder_by_pk`
- `salesOrderLines`
- `salesOrderLine_by_pk`

List queries support filtering, ordering, cursor pagination, grouping, and numeric aggregation.

### Controlled mutation

```text
executeCreateSalesOrder
```

The mutation maps to `ops.CreateSalesOrder` and returns:

- `SalesOrderID`
- `ClientOrderReference`
- `CustomerID`
- `ProductID`
- `OrderQuantity`
- `UnitPrice`
- `UnitPriceDiscount`
- `SubTotal`
- `Result`

The `Result` flag indicates the exact outcome of the request: `SUCCESS_CREATED` when the order is created for the first time, `SUCCESS_IDEMPOTENT` when the request is a safe retry for an already existing order (or `SUCCESS_IDEMPOTENT_RACE_CONDITION` when resolved after a concurrent millisecond-level race condition).

Direct create, update, and delete mutations for `SalesOrder` and `SalesOrderLine` are disabled in the Fabric API configuration. Applications must use `executeCreateSalesOrder`, preserving SQL validation, idempotency, and transactional integrity.

### GraphQL contract limitation

The exported GraphQL SDL represents the stored-procedure arguments as nullable even though SQL logically requires most of them:

- `ClientOrderReference`
- `CustomerID`
- `ProductID`
- `OrderQuantity`
- `DueDate`

SQL procedure validation and table constraints still protect data integrity, but generated GraphQL clients can treat required inputs as optional. `UnitPriceDiscount` is intentionally optional because the procedure defaults it to `0`.

GraphQL introspection is disabled for requests. The schema is reviewed through Fabric's native **Export schema** function.

## Security model

The project implements least privilege with two database roles.

### `ops_api_reader`

Granted `SELECT` on:

- `ops.SalesOrder`
- `ops.SalesOrderLine`
- `ops.vwSalesOrderDetails`

### `ops_api_writer`

Granted:

- `EXECUTE` on `ops.CreateSalesOrder`

Explicitly denied on both operational tables:

- `INSERT`
- `UPDATE`
- `DELETE`

This prevents the API write identity from bypassing procedure validation, price capture, transaction handling, constraints, and rollback behavior.

No passwords, tokens, credentials, or connection strings are stored in the repository.

## OneLake analytics

Microsoft Fabric automatically mirrors supported SQL tables to OneLake. The SQL analytics endpoint:

- provides read-only analytical access
- separates analytical queries from the transactional workload
- exposes mirrored operational and reference tables
- reflects environment-specific operational data independently of Deployment Pipeline promotion

### Verified endpoint state

At audit time, the source SQL Database and its SQL analytics endpoint both contained:

| Table | Source SQL Database | SQL analytics endpoint |
| --- | ---: | ---: |
| `ops.SalesOrder` | 2 | 2 |
| `ops.SalesOrderLine` | 2 | 2 |

The endpoint was therefore current with the transactional source at the time of validation.

### Mirroring limitations

- Mirroring is asynchronous.
- Replication-monitor row counts can temporarily represent an earlier completed state.
- The persisted computed column `LineTotal` is not exposed in the SQL analytics endpoint.
- `LineTotal` must be recalculated analytically from quantity, unit price, and discount.
- `ClientOrderReference`, stored as `uniqueidentifier` in the source database, is represented as `varchar` in the SQL analytics endpoint.

## Validation results

### Development

Validated results include:

- 847 AdventureWorksLT customers
- 295 AdventureWorksLT products
- 32 AdventureWorksLT sample sales-order headers
- 542 AdventureWorksLT sample sales-order lines
- transactional order creation
- duplicate-request protection
- successful idempotency validation (10 consecutive identical requests returned the same `SalesOrderID` without duplicating data)
- invalid quantity rejection
- nonexistent customer rejection
- nonexistent product rejection
- complete transaction rollback on failure
- GraphQL read operations
- stored-procedure GraphQL mutation
- disabled direct table mutations
- least-privilege database roles
- automatic OneLake mirroring
- current SQL analytics endpoint row counts

### Test

Validated results include:

- SQL Database definition deployed successfully
- GraphQL API definition deployed successfully
- associated SQL analytics endpoint created
- direct table mutations remained disabled
- stored-procedure mutation remained available
- minimal reference data created independently
- SQL procedure execution validated
- GraphQL mutation execution validated
- automatic mirroring validated
- Development operational data was not copied

The Test environment contained:

| Table | Rows |
| --- | ---: |
| `SalesLT.Customer` | 1 |
| `SalesLT.Product` | 1 |
| `ops.SalesOrder` | 2 |
| `ops.SalesOrderLine` | 2 |

Data independence was confirmed through different database identifiers, `ClientOrderReference` prefixes, products, monetary values, order identifiers, and timestamps between Development and Test.

## CI/CD

The project combines automated GitHub Actions verification with structured Fabric ALM promotion:

- **Automated Continuous Integration (`.github/workflows/ci.yml`):**
  - Runs automatically on every `push` to prevent regressions.
  - Executes **`Pytest`** to verify SQL and GraphQL contract invariants (including procedure definitions, constraints, and disabled direct table mutations).
  - Executes **`Ruff`** for Python linting and formatting compliance.
- **Source Control & Fabric Deployment Pipeline:**
  - Native GitHub source control for Fabric SQL Database project definitions and GraphQL API definitions as code.
  - Separate Development and Test workspaces managed through a two-stage Fabric Deployment Pipeline.
  - Promotion from `Development -> Test` takes place **after GitHub Actions CI passes**, moving definitions and metadata while keeping environment-specific operational data isolated.

The verified promotion path is:

```text
GitHub Actions CI (Pytest + Ruff) pass --> Development --> Test
```

The latest observed deployment completed successfully.

## Repository structure

```text
10_Fabric_Operational_Sales_API/
|-- .github/
|   +-- workflows/
|       +-- ci.yml
|-- OperationalSalesApi.GraphQLApi/
|-- OperationalSalesDatabase.SQLDatabase/
|-- docs/
|   |-- OPERATIONS.md
|   |-- RESTORE.md
|   +-- VALIDATION.sql
|-- screenshots/
|-- tests/
|-- LICENSE
|-- README.md
|-- pyproject.toml
+-- requirements-dev.txt
```

Fabric-generated SQL Database and GraphQL definitions are changed in Microsoft Fabric and committed through native Fabric Git integration. They are not edited manually in GitHub.

## Restore considerations

Git restores supported database and GraphQL definitions, but does not restore or recreate all environment state.

Not restored by Git alone:

- operational table data
- transaction history
- backup history
- Microsoft Entra identities
- workspace roles
- item permissions
- secrets and credentials
- capacity assignment
- regional configuration
- environment-specific API access assignments

See [`docs/RESTORE.md`](docs/RESTORE.md) for the restore procedure.

## Operational guidance

- Use `executeCreateSalesOrder` for writes.
- Do not grant direct operational-table DML to the API write identity.
- Use a new `ClientOrderReference` for each distinct intended order, and safely reuse the same `ClientOrderReference` when retrying failed or timed-out client calls.
- Inspect the returned `Result` flag (`SUCCESS_CREATED`, `SUCCESS_IDEMPOTENT`, or `SUCCESS_IDEMPOTENT_RACE_CONDITION`) to distinguish initial creation from idempotent retries.
- Refresh GraphQL metadata after supported database-schema changes.
- Monitor OneLake replication before validating analytical freshness.
- Recalculate `LineTotal` in analytical queries when the mirrored endpoint omits it.
- Validate identities, permissions, and environment-specific configuration after deployment or restore.

See [`docs/OPERATIONS.md`](docs/OPERATIONS.md) for operational procedures.

## Validation assets

- [`docs/VALIDATION.sql`](docs/VALIDATION.sql)
- [`docs/RESTORE.md`](docs/RESTORE.md)
- [`docs/OPERATIONS.md`](docs/OPERATIONS.md)

## Known limitations

- **SQL Database in Microsoft Fabric (Preview):** SQL Database in Fabric, including its promotion through Fabric Deployment Pipelines, is a Preview capability, and platform behavior may evolve prior to General Availability.
- **Asynchronous OneLake mirroring:** Mirroring from Fabric SQL Database to OneLake is asynchronous, so replication-monitor counts and analytical freshness in the SQL analytics endpoint can temporarily lag behind committed OLTP transactions.
- **Computed column limitation (`LineTotal`):** Persisted computed columns such as `LineTotal` on `ops.SalesOrderLine` are not exposed in the mirrored SQL analytics endpoint and must be recalculated analytically from `OrderQuantity`, `UnitPrice`, and `UnitPriceDiscount`.
- Fabric Trial capacity limits apply.
- GraphQL can return generic messages for some stored-procedure errors.
- Stored-procedure arguments appear nullable in the exported GraphQL SDL even when SQL logically requires them.
- GraphQL schema metadata must be refreshed after relevant database-schema changes.
- GraphQL introspection is disabled for requests.
- Some source SQL types can have different analytical representations, such as `uniqueidentifier` appearing as `varchar` in the SQL analytics endpoint.
- Database-level settings such as collation are not fully represented by Git integration.

## AI-assisted development disclosure

Developed by Kamil Soszka with Microsoft Copilot used as the sole AI-assisted development partner for architecture review, SQL and GraphQL refinement, documentation, validation, and troubleshooting. All environment operations, implementation decisions, testing, and final acceptance were performed by the project owner.

## Skills demonstrated

- Microsoft Fabric SQL Database (Preview)
- Transactional T-SQL and stored procedures
- Idempotent API design and optimistic concurrency
- GraphQL API design and contract governance
- Database roles and least privilege
- OneLake automatic mirroring and SQL analytics endpoint
- CI/CD with GitHub Actions (`Pytest`, `Ruff`)
- GitHub integration and Fabric Deployment Pipelines
- Development and Test environment isolation
- Translytical architecture
- Validation and technical documentation

## License

This project is licensed under the MIT License. See [LICENSE](LICENSE) for details.
