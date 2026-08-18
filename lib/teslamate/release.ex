defmodule TeslaMate.Release do
  @app :teslamate

  import Ecto.Query
  alias TeslaMate.Repo

  def migrate do
    for repo <- repos() do
      {:ok, _, _} = Ecto.Migrator.with_repo(repo, &Ecto.Migrator.run(&1, :up, all: true))
    end
  end

  def rollback(repo, version) do
    for r <- repos(), r == repo do
      {:ok, _, _} = Ecto.Migrator.with_repo(repo, &Ecto.Migrator.run(&1, :down, to: version))
    end
  end

  @doc """
  Prints a fresh VAPID key pair for Web Push notifications.

  Meant for releases, where mix is not available:

      bin/teslamate eval 'TeslaMate.Release.gen_web_push_keys()'
  """
  def gen_web_push_keys do
    {:ok, _apps} = Application.ensure_all_started(:crypto)

    %{public_key: public_key, private_key: private_key} =
      TeslaMate.Notifications.WebPush.Vapid.generate_keys()

    IO.puts("""

    WEB_PUSH_VAPID_PUBLIC_KEY=#{public_key}
    WEB_PUSH_VAPID_PRIVATE_KEY=#{private_key}
    WEB_PUSH_VAPID_SUBJECT=mailto:you@example.com
    """)
  end

  def seconds_since_last_migration do
    Repo.one(
      from(m in "schema_migrations",
        select: fragment("EXTRACT(EPOCH FROM age(NOW(), ?::timestamp))::BIGINT", m.inserted_at),
        order_by: [desc: m.inserted_at],
        limit: 1
      )
    )
  end

  defp repos do
    Application.ensure_all_started(:ssl)
    Application.load(@app)
    Application.fetch_env!(@app, :ecto_repos)
  end
end
