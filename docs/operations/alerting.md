# Alerting

Prometheus evaluates the alert rules, and Alertmanager sends what fires
([ADR 0011](../decisions/0011-alerting-with-alertmanager-and-telegram.md)). Both run in the
cluster (kube-prometheus-stack, `kubernetes/infrastructure/kube-prometheus-stack/`).

| Severity | Goes to | Repeated while firing |
|---|---|---|
| `critical` | Telegram | every 4 hours |
| `warning` | Gmail | every 24 hours |
| `info`, `none` | nowhere | |
| `Watchdog` (always fires) | Uptime Kuma's push monitor, as a heartbeat | every 2 minutes |

Alerts are grouped by alert name and namespace, so ten crashlooping pods in one namespace are one
message. A message is sent again when the alert resolves. A `critical` alert silences the
`warning` with the same name in the same namespace.

## Who watches the alerting

Alerts come from inside the cluster, so they cannot report that the cluster, Prometheus or
Alertmanager is down. Uptime Kuma, in an LXC on Proxmox, covers that, and the two watch each
other ([ADR 0011](../decisions/0011-alerting-with-alertmanager-and-telegram.md), #130):

- **Heartbeat:** the chart's `Watchdog` alert always fires. Alertmanager sends it every 2
  minutes to the push monitor `Alertmanager watchdog` in Uptime Kuma. When nothing has arrived
  for 10 minutes, Uptime Kuma sends to Telegram: Alertmanager, Prometheus, the cluster or the
  network from the cluster is down.
- **The other way:** Prometheus scrapes Uptime Kuma's `/metrics` every minute.
  `UptimeKumaDown` (critical, Telegram) fires when that fails for 5 minutes.

Setup and tests: [Uptime Kuma](../services/uptime-kuma.md#watchdog-heartbeat-and-metrics).

## Where the configuration is

- `alertmanager-externalsecret.yaml`: the whole `alertmanager.yaml` (routes, receivers,
  inhibit rules). External Secrets renders it into the Secret `alertmanager-config` with five
  values from SSM, so the routing is in Git but the token, the password, the chat id, the
  mail address and the heartbeat's push URL are not. The HelmRelease points Alertmanager at that Secret
  (`alertmanagerSpec.configSecret`).
- `backup-prometheusrule.yaml`: our own rule, `BackupJobMissed` (see
  [Backups](backups.md#alerts-when-a-backup-stops)).
- `uptime-kuma-scrapeconfig.yaml` and `uptime-kuma-prometheusrule.yaml`: the scrape of Uptime
  Kuma and `UptimeKumaDown`. The other rules are the chart's defaults.
- `alertmanager-templates-configmap.yaml`: the Telegram message (what fired, in which
  namespace, pod or node, since when, and a link to the runbook). Mail uses Alertmanager's
  default HTML. Times are in UTC.

| SSM parameter (SecureString) | What |
|---|---|
| `/homelab/monitoring/telegram-bot-token` | The bot's token from @BotFather |
| `/homelab/monitoring/telegram-chat-id` | The chat the bot writes to (a number) |
| `/homelab/monitoring/gmail-address` | The Gmail account that sends and receives |
| `/homelab/monitoring/gmail-app-password` | An app password for that account |
| `/homelab/monitoring/uptime-kuma-watchdog-url` | The push URL of the `Alertmanager watchdog` monitor (holds its token) |
| `/homelab/monitoring/uptime-kuma-api-key` | An Uptime Kuma API key, for Prometheus to read `/metrics` |

## Set up the receivers (once)

1. **Telegram bot:** in Telegram, talk to @BotFather, `/newbot`, and keep the token. Send the
   new bot any message, then find the chat id in `"chat":{"id":...}` of:

   ```sh
   curl -s "https://api.telegram.org/bot<token>/getUpdates"
   ```

2. **Gmail app password:** turn on 2-Step Verification for the Google account, then create an
   app password at <https://myaccount.google.com/apppasswords> (name it `alertmanager`).
3. Store the values in SSM as SecureStrings, in the AWS Console
   ([secrets.md](../cluster/secrets.md#adding-a-secret)), so they stay out of the shell history.
4. Only then merge a change that adds or renames them: the ExternalSecret is part of the
   `infrastructure` Kustomization, which is not Ready (and holds back `apps`) while a
   parameter is missing.

## Check and test

```sh
kubectl -n monitoring get externalsecret alertmanager-config          # STATUS SecretSynced
kubectl -n monitoring logs alertmanager-kube-prometheus-stack-alertmanager-0 -c alertmanager \
  | grep -i 'configuration'                                          # "Completed loading of configuration file"
```

Send a test alert of each severity. It resolves by itself after 5 minutes (`resolve_timeout`),
which sends the resolved message too. The two alerts need different names: a critical alert
silences a warning with the same name in the same namespace (the inhibit rules). The `sleep`
gives the port-forward time to start, and each `curl` should print `200`:

```sh
kubectl -n monitoring port-forward svc/kube-prometheus-stack-alertmanager 9093:9093 &
sleep 3
for severity in critical warning; do
  curl -sS -o /dev/null -w "$severity: %{http_code}\n" -X POST http://localhost:9093/api/v2/alerts \
    -H 'Content-Type: application/json' \
    -d "[{\"labels\":{\"alertname\":\"TestAlert-$severity\",\"severity\":\"$severity\",\"namespace\":\"monitoring\"},\"annotations\":{\"summary\":\"Test of the $severity route\"}}]"
done
kill %1
```

The critical one arrives in Telegram within a minute (`group_wait` is 30 seconds), the warning
one in Gmail.

## Silence an alert

For planned work, silence it in Alertmanager's UI (with the port-forward above:
<http://localhost:9093>, New Silence) or with `amtool silence add`, for a fixed time. To stop an
alert for good, change its rule in Git instead (#131).
