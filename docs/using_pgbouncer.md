## Using PgBouncer and a Separate Lock Database

`Que::Adapters::ActiveRecordWithLock` uses two ActiveRecord connection pools:

* a **job pool**, used to find jobs (`SELECT ... FOR UPDATE SKIP LOCKED` inside a transaction) and to run and record the result of jobs, and
* a **lock pool**, used only for `pg_try_advisory_lock` / `pg_advisory_unlock`.

A worker therefore holds one connection from each pool, i.e. two connections. The healthcheck middleware does not touch the database and does not add to this.

```ruby
Que.connection = Que::Adapters::ActiveRecordWithLock.new(
  job_connection_pool: JobRecord.connection_pool,
  lock_connection_pool: LockDatabaseRecord.connection_pool,
  prepared_statements: false, # see below
)
```

### The job pool can use transaction pooling

The advisory lock is the only session-level state Que needs, and it lives on the lock pool. The job pool only holds row locks for the length of a single transaction, so it's safe behind PgBouncer's `pool_mode = transaction`.

The exception is prepared statements. Que prepares its statements per client connection when it is not inside a transaction, and under transaction pooling the next query may land on a backend that never saw the `PREPARE`. Disable them for the adapter:

```ruby
Que::Adapters::ActiveRecordWithLock.new(
  job_connection_pool: ...,
  lock_connection_pool: ...,
  prepared_statements: false,
)

# or, after construction:
adapter.prepared_statements = false
```

`prepared_statements:` defaults to `nil`, which defers to the global `Que.disable_prepared_statements`. `true` or `false` overrides the global setting for that adapter only. Also set `prepared_statements: false` for the job database in `database.yml` so ActiveRecord itself doesn't prepare statements.

Your job code runs on this pool too, so avoid session state in jobs: no `SET`, session advisory locks, `LISTEN` or temp tables outside a transaction.

### The lock pool needs a stable session

An advisory lock belongs to the Postgres backend that took it, and the unlock must run on that same backend. Use a separate PgBouncer database entry for the lock pool with `pool_mode = session` (or connect to Postgres directly), and:

* size it to at least the number of lock-pool connections per process times the number of processes;
* set `server_idle_timeout = 0` (or very high) and a large `server_lifetime`. If a backend holding locks is closed the locks are released and another worker can pick up a job that is still running.

`lock_job_with_lock_database` and `unlock_job` each check a connection out of the lock pool separately, so the unlock only reaches the right backend if the pool returns the same connection to that thread. This holds for a single-threaded worker with a lock pool of size 1. Verify it before running multiple worker threads against one lock pool.
