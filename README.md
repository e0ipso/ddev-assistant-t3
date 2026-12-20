[![add-on registry](https://img.shields.io/badge/DDEV-Add--on_Registry-blue)](https://addons.ddev.com)
[![tests](https://github.com/e0ipso/ddev-assistant-t3/actions/workflows/tests.yml/badge.svg?branch=main)](https://github.com/e0ipso/ddev-assistant-t3/actions/workflows/tests.yml?query=branch%3Amain)
[![last commit](https://img.shields.io/github/last-commit/e0ipso/ddev-assistant-t3)](https://github.com/e0ipso/ddev-assistant-t3/commits)
[![release](https://img.shields.io/github/v/release/e0ipso/ddev-assistant-t3)](https://github.com/e0ipso/ddev-assistant-t3/releases/latest)

# DDEV Assistant T3

## Overview

This add-on installs [T3 Code](https://github.com/pingdotgg/t3code) in the DDEV `web` container and adds a `ddev t3 start` command that runs `t3 serve` in the foreground.

T3 is exposed through the active DDEV project hostname:

- `http://<project>.ddev.site:<http-port>`
- `https://<project>.ddev.site:<https-port>`

The default ports are calculated from the DDEV project name so multiple projects usually get different port pairs without manual coordination.

## Installation

```bash
ddev add-on get e0ipso/ddev-assistant-t3
ddev restart
```

After installation, make sure to commit the `.ddev` directory to version control.

T3 runs on the project's Node.js version, and `ddev t3 start` refuses versions that the installed T3 doesn't support, according to the `engines` field of its npm package. The npm package `t3` is a launcher: the first `ddev t3 start` of each T3 version downloads T3's prebuilt runtime, several hundred MB, into the project's T3 state volume, so it needs network access.

## Usage

| Command | Description |
| ------- | ----------- |
| `ddev t3 start` | Start `t3 serve` in the web container and stream logs |
| `ddev t3 pair` | Print a pairing link for the running T3 that uses the project URL |
| `ddev t3 help` | Show command help |

`ddev t3 start` prints the HTTP and HTTPS URLs before starting T3. Press `Ctrl-C` to stop T3.

Those URLs only work on the machine running DDEV. To reach T3 from another machine, see [Remote access](#remote-access-tailscale-lan).

## Connecting the desktop app

With T3 running, run this in another terminal:

```bash
ddev t3 pair
```

It prints a pairing URL and a `t3code://` app link on the project's HTTPS URL, for example `https://<project>.ddev.site:<https-port>/pair#token=...`. Open the app link, or add the pairing URL as a remote environment in the T3 desktop app. The token expires after 5 minutes unless you pass `--ttl`, for example `--ttl 15m`, and `--label` names the device in T3's connections list.

Don't pair with the "Connection string" or "Pairing URL" that `ddev t3 start` shows. T3 builds those from the web container's IP address, which changes when DDEV recreates the container, and the desktop app keeps the address it paired through. A connection paired through the project URL survives `ddev restart`, `ddev poweroff` and reboots:

- The ports are fixed in `.ddev/config.assistant-t3.yaml`, and `ddev-router` finds the container by its service name, not its IP.
- T3's pairings and sessions live in the project's state volume. A session lasts 30 days and renews while the app is connected.
- The desktop app reconnects by itself once T3 is running again.

`*.ddev.site` resolves to `127.0.0.1` through public DNS, so without a network connection the name stops resolving once the cached answer expires. To work offline, add the project to `/etc/hosts` on your machine:

```text
127.0.0.1 <project>.ddev.site
```

The HTTPS URL uses DDEV's mkcert certificate. `mkcert -install`, part of DDEV's installation, adds its CA to the system and browser trust stores that the desktop app uses.

`ddev-router` terminates TLS and reports the original scheme to T3 in the `X-Forwarded-Proto` header. For WebSocket upgrades it sends `wss`, which T3 doesn't recognise as TLS, so T3 would check the desktop app's DPoP proof against an `http://` URL and refuse the WebSocket with "could not establish a WebSocket connection". The add-on writes `.ddev/traefik/config/config.assistant-t3.yaml`, which routes the HTTPS port through a middleware that always sends `https`.

This add-on does not install or validate assistant provider CLIs such as Claude, Codex, Gemini, Grok, OpenCode, or Cursor Agent. Install those separately in the `web` container when needed.

## Remote access (Tailscale, LAN)

Two things get in the way of a request arriving from a Tailscale peer or another host on
the LAN:

1. `ddev-router` binds its host ports to `localhost` unless the global
   [`router_bind_all_interfaces`](https://ddev.readthedocs.io/en/stable/users/configuration/config/#router_bind_all_interfaces)
   setting is enabled.
2. `ddev-router` routes by `Host` header. It only answers to the project hostnames, so a
   request for `http://laptop.tailnet.ts.net:20500` gets a 404 even once the port is
   reachable.

T3 itself is not the problem: it already binds `0.0.0.0` inside the web container.

`ASSISTANT_T3_DIRECT_BIND_ADDRESS` publishes the T3 port straight from the web container
to one or more host addresses, skipping `ddev-router` and its hostname matching. It takes
a comma-separated list, and each entry becomes its own host binding on the same port. It
defaults to `127.0.0.1`, so out of the box T3 is also available at
`http://127.0.0.1:<direct-port>` and nothing is published beyond the machine.

Add the machine's Tailscale IP, from `tailscale ip -4`, to reach T3 from the tailnet:

```bash
ddev dotenv set .ddev/.env.assistant-t3 --assistant-t3-direct-bind-address=127.0.0.1,100.91.141.70
ddev add-on get e0ipso/ddev-assistant-t3
ddev restart
```

Local browsers keep using `http://127.0.0.1:<direct-port>` and tailnet peers use
`http://100.91.141.70:<direct-port>`, with nothing exposed to any other network.

To pair another device over the tailnet, put the machine's MagicDNS name and the direct
port in the link. MagicDNS names stay the same, and they resolve to the Tailscale IP that
T3 is published on:

```bash
ddev t3 pair --base-url http://<machine>.<tailnet>.ts.net:<direct-port>
```

Setting the value to `0.0.0.0` publishes on every interface instead, and setting it to nothing at
all leaves only the `ddev-router` ports.

`ddev t3 start` then prints the direct address alongside the project URLs. The direct
port defaults to `10000 + offset`, using the same offset as the router ports, and can be
overridden with `--assistant-t3-direct-port`.

Installation fails with an explanation if the list repeats an address, or if it mixes
`0.0.0.0` or `[::]` with a specific one; both cases would otherwise leave the web
container unable to bind its ports and take `ddev start` down with it.

To turn remote access off again, clear the value and re-run the add-on; the generated
`.ddev/docker-compose.assistant-t3.yaml` then publishes no ports.

### Choosing bind addresses

| Value | Reachable from | If Tailscale is not running |
| ----- | -------------- | --------------------------- |
| `127.0.0.1` (default) | The DDEV machine only | Unaffected |
| `127.0.0.1,<tailscale-ip>` | The DDEV machine and the tailnet | `ddev start` fails until the address exists or the entry is removed |
| `0.0.0.0` | The DDEV machine, the tailnet, and every other network the machine is on | Unaffected |

Docker binds published ports when the container starts and fails if the address is not on
the host, so listing a Tailscale IP ties `ddev start` to `tailscaled` running:

```text
Error response from daemon: failed to bind host port for 100.91.141.70:16060:
cannot assign requested address
```

The whole project fails to start, not just T3. The address itself is stable, and it is
present whenever `tailscaled` is running, including while the machine is offline. Only
stopping the daemon removes it. If that happens, drop the entry from
`ASSISTANT_T3_DIRECT_BIND_ADDRESS`, re-run the add-on, and `ddev start` again. `0.0.0.0`
avoids the coupling entirely, at the price of publishing T3 on every attached network.

The direct port is plain HTTP. Traffic across the tailnet is still encrypted by
WireGuard, but browsers withhold some APIs outside a secure context, and the port carries
no TLS for LAN clients.

### Security

T3 drives assistant CLIs that execute code in the web container, so a client that T3
accepts controls those assistants and, through them, the project. T3 refuses WebSocket
connections without a credential. A device gets one by pairing with a one-time token from
`ddev t3 pair`, which expires after 5 minutes unless you pass `--ttl`. The session that
pairing creates lasts 30 days. Treat pairing links and the output of `ddev t3 start` like
passwords.

The direct port serves plain HTTP. On any address other than `127.0.0.1`, the pairing token
and the session cross the network without encryption. Tailscale encrypts traffic between
peers, but a LAN or public Wi-Fi does not. Prefer listing the specific addresses you need
over `0.0.0.0`, which also publishes T3 on coffee-shop Wi-Fi and every other attached
network, and leave remote access off when it is not needed.

## Telemetry

T3 sends usage data to its developers by default ([T3's telemetry docs](https://github.com/pingdotgg/t3code/blob/main/docs/user/telemetry.md)). The add-on turns that off: `ddev t3 start` runs T3 with `T3CODE_TELEMETRY_ENABLED=false`. To turn it on:

```bash
ddev dotenv set .ddev/.env.assistant-t3 --assistant-t3-telemetry-enabled=true
```

The change applies the next time you run `ddev t3 start`. A `T3CODE_TELEMETRY_ENABLED` value the project already passes to the web container, for example through `web_environment`, takes precedence over this setting.

## Advanced Customization

Configuration lives in these files:

| File | Purpose |
| ---- | ------- |
| `.ddev/.env.assistant-t3` | T3 version, port and telemetry settings |
| `.ddev/config.assistant-t3.yaml` | Generated DDEV web port exposure |
| `.ddev/docker-compose.assistant-t3.yaml` | Generated T3 state volume mount, and direct host port publishing when remote access is enabled |
| `.ddev/traefik/config/config.assistant-t3.yaml` | Generated Traefik middleware forcing `X-Forwarded-Proto: https` on T3 HTTPS/WebSocket traffic |
| `.ddev/t3/settings.json` | T3 server settings, using T3's settings schema |

T3 keeps its runtime state outside the project `.ddev` directory, in the Docker volume `ddev-<project>-assistant`, which the `web` container mounts at `/mnt/assistant-t3`. The add-on sets `T3CODE_HOME=/mnt/assistant-t3` for the whole `web` container, so `t3` in a `ddev ssh` shell uses the same T3 installation and state as `ddev t3 start`. The state includes device pairings, the server identity, T3's database and the downloaded runtime, so it survives `ddev restart`, `ddev poweroff` and web image rebuilds. Each project has its own volume, so no other project's containers can read its T3 credentials. The add-on links T3's runtime `settings.json` back to `.ddev/t3/settings.json` so the user-editable server settings remain safe to commit.

To override the exposed ports or installed T3 version:

```bash
ddev dotenv set .ddev/.env.assistant-t3 --assistant-t3-http-port=21000
ddev dotenv set .ddev/.env.assistant-t3 --assistant-t3-https-port=21001
ddev dotenv set .ddev/.env.assistant-t3 --assistant-t3-version=0.1.11
ddev add-on get e0ipso/ddev-assistant-t3
ddev restart
```

Port and version changes are rendered into generated DDEV files during `ddev add-on get`, so re-run the add-on installation and restart after editing `.ddev/.env.assistant-t3`.

`ASSISTANT_T3_VERSION` accepts an npm dist-tag such as `latest` or an exact version. With a dist-tag, `ddev restart` installs the version the tag currently points to; the web image build checks the npm registry, so it needs network access. Updates installed inside a running container are lost when DDEV recreates it.

All customization options (use with caution):

| Variable | Flag | Default |
| -------- | ---- | ------- |
| `ASSISTANT_T3_VERSION` | `--assistant-t3-version` | `latest` |
| `ASSISTANT_T3_HTTP_PORT` | `--assistant-t3-http-port` | Calculated from `DDEV_SITENAME` |
| `ASSISTANT_T3_HTTPS_PORT` | `--assistant-t3-https-port` | Calculated from `DDEV_SITENAME` |
| `ASSISTANT_T3_CONTAINER_PORT` | `--assistant-t3-container-port` | `3773` |
| `ASSISTANT_T3_DIRECT_BIND_ADDRESS` | `--assistant-t3-direct-bind-address` | `127.0.0.1`. Comma-separated list of host addresses; empty publishes nothing |
| `ASSISTANT_T3_DIRECT_PORT` | `--assistant-t3-direct-port` | Calculated from `DDEV_SITENAME` |
| `ASSISTANT_T3_TELEMETRY_ENABLED` | `--assistant-t3-telemetry-enabled` | `false`. `true` lets T3 send usage data to its developers, from the next `ddev t3 start` |

The default port pair uses this algorithm:

```bash
hash="$(printf '%s' "${DDEV_SITENAME}" | cksum | awk '{print $1}')"
offset="$(( (hash % 4500) * 2 ))"
http_port="$(( 20000 + offset ))"
https_port="$(( http_port + 1 ))"
```

Hash collisions are possible. Override the ports if two projects calculate the same pair.

## Upgrading from versions that kept state in a project directory

Earlier versions mounted the state volume at `/mnt/ddev-global-cache/assistant-t3` and kept T3's state one level down, in a directory named after the project. After you upgrade the add-on and run `ddev restart`, the first `ddev t3 start` moves that state to the root of the volume, so paired devices keep their access. If T3 already created new state at the root, for example because you ran `t3 serve` in a `ddev ssh` shell first, `ddev t3 start` stops and tells you which copy to delete.

On DDEV versions earlier than v1.25.6, the volume used to hide the `assistant-t3` directory of DDEV's shared `ddev-global-cache` volume. It no longer does, so state left there by add-on versions without the state volume becomes visible in this project's `web` container again. Other projects' containers could always see it. Delete it as shown in the next section.

Those versions set `T3CODE_HOME` only for `ddev t3 start`. Running `t3` in a `ddev ssh` shell downloaded a second copy of T3 into `~/.t3` inside the container. `ddev restart` recreates the container and removes that copy.

## Upgrading from versions without the state volume

Earlier versions of this add-on kept T3's state in DDEV's shared `ddev-global-cache` volume. DDEV v1.25.6 and later no longer mount that volume in the `web` container, so T3 lost its state, and paired devices their access, each time DDEV recreated the container.

The add-on does not migrate the old state. After you upgrade the add-on and run `ddev restart`, pair your devices with T3 again one time. State written by earlier versions stays in the `ddev-global-cache` volume, where nothing uses it any more. To free that space, remove it through a throwaway container that mounts the volume:

```bash
docker run --rm -v ddev-global-cache:/mnt/ddev-global-cache ddev/ddev-utilities rm -rf /mnt/ddev-global-cache/assistant-t3/<project>
```

## Removal

```bash
ddev add-on remove assistant-t3
ddev restart
```

Removal deletes the generated DDEV files but keeps `.ddev/.env.assistant-t3` and `.ddev/t3/settings.json`, so a later reinstall picks your settings up again. Delete them by hand if you don't need them.

Removal also keeps the `ddev-<project>-assistant` volume, because it holds your T3 pairings and data. `ddev delete` removes it with the project. To remove it without deleting the project, stop the project and remove the volume:

```bash
ddev stop
docker volume rm ddev-<project>-assistant
```

## Credits

**Contributed and maintained by [@e0ipso](https://github.com/e0ipso)**
