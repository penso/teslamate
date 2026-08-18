defmodule Mix.Tasks.Teslamate.WebPush.GenKeys do
  @shortdoc "Generates a VAPID key pair for Web Push notifications"

  @moduledoc """
  Generates the VAPID key pair used to sign Web Push messages.

      $ mix teslamate.web_push.gen_keys

  Store the output in `WEB_PUSH_VAPID_PUBLIC_KEY` and
  `WEB_PUSH_VAPID_PRIVATE_KEY` and keep it stable: generating a new pair
  invalidates every browser subscription that already exists.
  """

  use Mix.Task

  alias TeslaMate.Notifications.WebPush.Vapid

  @impl Mix.Task
  def run(_args) do
    {:ok, _apps} = Application.ensure_all_started(:crypto)

    %{public_key: public_key, private_key: private_key} = Vapid.generate_keys()

    Mix.shell().info("""

    Add the following to your environment:

    WEB_PUSH_VAPID_PUBLIC_KEY=#{public_key}
    WEB_PUSH_VAPID_PRIVATE_KEY=#{private_key}
    WEB_PUSH_VAPID_SUBJECT=mailto:you@example.com

    Keep the private key secret and do not regenerate it: existing browser
    subscriptions are bound to this key pair.
    """)
  end
end
