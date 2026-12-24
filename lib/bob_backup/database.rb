# frozen_string_literal: true

module BobBackup
  # The database part of a copy: pg_dump and the row counts read the same snapshot.
  module Database
    LOCK_WAIT = '5min'
    STATEMENT_LIMIT = '10min'
    ENV_NAMES = { host: 'PGHOST', port: 'PGPORT', user: 'PGUSER', password: 'PGPASSWORD', dbname: 'PGDATABASE',
                  sslmode: 'PGSSLMODE', sslrootcert: 'PGSSLROOTCERT', sslcert: 'PGSSLCERT',
                  sslkey: 'PGSSLKEY' }.freeze

    module_function

    # Yields the pg_dump environment, the pg_dump command and the row counts. The snapshot
    # is only there while the block runs. It has its own connection, so what the run saves
    # about itself is not part of this transaction.
    def with_snapshot
      pool = ActiveRecord::Base.connection_pool
      connection = pool.checkout

      connection.transaction(isolation: :repeatable_read) do
        connection.execute("SET LOCAL statement_timeout = '#{STATEMENT_LIMIT}'")
        connection.execute('SET LOCAL idle_in_transaction_session_timeout = 0')
        snapshot = connection.select_value('SELECT pg_export_snapshot()')

        yield program_env(connection), command(snapshot), row_counts(connection)
      end
    rescue ActiveRecord::ActiveRecordError => e
      BobBackup.log_error('snapshot failed', e)

      raise Failed, 'dump_failed'
    ensure
      pool.checkin(connection) if connection
    end

    def command(snapshot)
      ['pg_dump', '--format=custom', '--no-password', "--snapshot=#{snapshot}", "--lock-wait-timeout=#{LOCK_WAIT}"]
    end

    # The password goes to pg_dump in its environment, never in its command line.
    def program_env(connection)
      info = connection.raw_connection.conninfo_hash

      ENV_NAMES.filter_map { |key, name| [name, info[key]] if info[key].present? }.to_h
    end

    def row_counts(connection)
      tables = connection.select_rows(<<~SQL.squish)
        SELECT schemaname, tablename FROM pg_tables
        WHERE schemaname NOT IN ('pg_catalog', 'information_schema') ORDER BY 1, 2
      SQL

      tables.to_h do |schema, table|
        name = "#{connection.quote_column_name(schema)}.#{connection.quote_column_name(table)}"

        ["#{schema}.#{table}", connection.select_value("SELECT count(*) FROM #{name}")]
      end
    end
  end
end
