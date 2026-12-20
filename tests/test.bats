#!/usr/bin/env bats

# Bats is a testing framework for Bash
# Documentation https://bats-core.readthedocs.io/en/stable/
# Bats libraries documentation https://github.com/ztombol/bats-docs

# For local tests, install bats-core, bats-assert, bats-file, bats-support
# And run this in the add-on root directory:
#   bats ./tests/test.bats
# To exclude release tests:
#   bats ./tests/test.bats --filter-tags '!release'
# For debugging:
#   bats ./tests/test.bats --show-output-of-passing-tests --verbose-run --print-output-on-failure

setup() {
  set -eu -o pipefail

  # Override this variable for your add-on:
  export GITHUB_REPO=e0ipso/ddev-assistant-t3

  TEST_BREW_PREFIX="$(brew --prefix 2>/dev/null || true)"
  export BATS_LIB_PATH="${BATS_LIB_PATH}:${TEST_BREW_PREFIX}/lib:/usr/lib/bats"
  bats_load_library bats-assert
  bats_load_library bats-file
  bats_load_library bats-support

  export DIR="$(cd "$(dirname "${BATS_TEST_FILENAME}")/.." >/dev/null 2>&1 && pwd)"
  export PROJNAME="test-$(basename "${GITHUB_REPO}")"
  export STATE_VOLUME="ddev-${PROJNAME}-assistant"
  mkdir -p "${HOME}/tmp"
  export TESTDIR="$(mktemp -d "${HOME}/tmp/${PROJNAME}.XXXXXX")"
  export DDEV_NONINTERACTIVE=true
  export DDEV_NO_INSTRUMENTATION=true
  ddev delete -Oy "${PROJNAME}" >/dev/null 2>&1 || true
  docker volume rm "${STATE_VOLUME}" >/dev/null 2>&1 || true
  cd "${TESTDIR}"
  run ddev config --project-name="${PROJNAME}" --project-tld=ddev.site
  assert_success
  run ddev start -y
  assert_success
}

health_checks() {
  local expected_http_port="${1}"
  local expected_https_port="${2}"
  local expected_container_port="${3:-3773}"
  # Space-separated, so the loop below can check every published binding.
  local expected_direct_bind_addresses="${4:-}"
  local expected_direct_port="${5:-}"
  local expected_address

  assert_file_exists ".ddev/commands/web/t3"
  run test -x ".ddev/commands/web/t3"
  assert_success
  assert_file_exists ".ddev/config.assistant-t3.yaml"
  assert_file_exists ".ddev/traefik/config/config.assistant-t3.yaml"
  assert_file_exists ".ddev/web-build/Dockerfile.assistant-t3"
  assert_file_exists ".ddev/.env.assistant-t3"
  assert_file_exists ".ddev/t3/settings.json"

  # The compose file always mounts the T3 state volume, and only publishes
  # ports when a direct bind address is set.
  assert_file_exists ".ddev/docker-compose.assistant-t3.yaml"
  run grep -F -- "- assistant-t3-state:/mnt/assistant-t3" ".ddev/docker-compose.assistant-t3.yaml"
  assert_success
  run grep -F -- "T3CODE_HOME: /mnt/assistant-t3" ".ddev/docker-compose.assistant-t3.yaml"
  assert_success
  if [ -z "${expected_direct_bind_addresses}" ]; then
    run grep -E "^[[:space:]]*ports:" ".ddev/docker-compose.assistant-t3.yaml"
    assert_failure
  else
    for expected_address in ${expected_direct_bind_addresses}; do
      run grep -F "\"${expected_address}:${expected_direct_port}:${expected_container_port}\"" ".ddev/docker-compose.assistant-t3.yaml"
      assert_success
      run docker port "ddev-${PROJNAME}-web" "${expected_container_port}"
      assert_success
      assert_output --partial "${expected_address}:${expected_direct_port}"
    done
  fi

  run grep -F '"enableAssistantStreaming": false' ".ddev/t3/settings.json"
  assert_success
  run grep -F '"automaticGitFetchInterval": 30000' ".ddev/t3/settings.json"
  assert_success
  run grep -F '"instanceId": "codex"' ".ddev/t3/settings.json"
  assert_success
  run grep -F '"model": "gpt-5.4-mini"' ".ddev/t3/settings.json"
  assert_success
  run grep -F '"opencode":' ".ddev/t3/settings.json"
  assert_success

  # The t3 npm package is a launcher with no dependencies, so the image needs
  # no compilers, and running it during the build would download the runtime
  # into the image.
  run grep -E "apt-get|t3 --version" ".ddev/web-build/Dockerfile.assistant-t3"
  assert_failure

  run grep -E "container_port: ${expected_container_port}$" ".ddev/config.assistant-t3.yaml"
  assert_success
  run grep -E "http_port: ${expected_http_port}$" ".ddev/config.assistant-t3.yaml"
  assert_success
  run grep -E "https_port: ${expected_https_port}$" ".ddev/config.assistant-t3.yaml"
  assert_success
  run grep -E "^nodejs_version:" ".ddev/config.assistant-t3.yaml"
  assert_failure

  run grep -F -- "- http-${expected_https_port}" ".ddev/traefik/config/config.assistant-t3.yaml"
  assert_success
  run grep -F -- "service: \"${PROJNAME}-web-${expected_container_port}\"" ".ddev/traefik/config/config.assistant-t3.yaml"
  assert_success
  run grep -F -- "X-Forwarded-Proto: \"https\"" ".ddev/traefik/config/config.assistant-t3.yaml"
  assert_success

  assert_single_t3_install

  run ddev t3 help
  assert_success
  assert_output --partial "ddev t3 start"

  run timeout 20s ddev t3 start
  assert_failure 124
  assert_output --partial "http://${PROJNAME}.ddev.site:${expected_http_port}"
  assert_output --partial "https://${PROJNAME}.ddev.site:${expected_https_port}"
  assert_output --partial "Starting T3 in the web container"
  refute_output --partial "EROFS"

  if [ -n "${expected_direct_bind_addresses}" ]; then
    assert_output --partial ":${expected_direct_port} (direct"
    assert_direct_port_answers "${expected_direct_port}"
  fi

  # Running the server must not have created a second T3 home either.
  run ddev exec bash -c 'test ! -e "${HOME}/.t3"'
  assert_success

  assert_traefik_https_proto "${expected_https_port}" "${expected_container_port}"
  assert_settings_link_writable
  assert_state_persists
}

# The t3 npm launcher downloads its runtime into T3CODE_HOME, or into ~/.t3 when
# it is unset. Every shell in the web container has to get the project's
# T3CODE_HOME, so "t3" in a "ddev ssh" shell runs the same copy of T3, with the
# same state, as "ddev t3 start".
assert_single_t3_install() {
  run ddev exec printenv T3CODE_HOME
  assert_success
  assert_output "/mnt/assistant-t3"

  run ddev exec bash -lc 'echo "${T3CODE_HOME}"'
  assert_success
  assert_output "/mnt/assistant-t3"

  # The image hands the volume to the web container user, so a shell can
  # download the runtime before "ddev t3 start" ever ran.
  run ddev exec bash -c 'test -w "${T3CODE_HOME}"'
  assert_success

  run ddev exec bash -lc "type -a t3"
  assert_success
  assert_equal "$(printf '%s\n' "${output}" | grep -c '^t3 is ')" 1

  run ddev exec bash -lc "t3 --version"
  assert_success
  assert_output --partial "t3"

  run ddev exec bash -c 'ls -d "${T3CODE_HOME}"/runtime/versions/*'
  assert_success
  run ddev exec bash -c 'test ! -e "${HOME}/.t3"'
  assert_success
  run ddev exec sudo test -e /root/.t3
  assert_failure
}

# Traefik sends X-Forwarded-Proto: wss on WebSocket upgrades by default, which
# breaks T3 Code's DPoP htu validation (pingdotgg/t3code#40725). Verify that
# ddev-router delivers X-Forwarded-Proto: https to the web container on /ws.
assert_traefik_https_proto() {
  local https_port="${1}"
  local container_port="${2}"
  local probe_script="${TESTDIR}/.t3-xfp-probe.js"

  ddev exec bash -c "pkill -f 't3 serve'" >/dev/null 2>&1 || true

  cat > "${probe_script}" <<EOF
const http = require("http");
const server = http.createServer((req, res) => {
  res.writeHead(200, { "content-type": "text/plain" });
  res.end(req.headers["x-forwarded-proto"] || "");
});
server.on("upgrade", (req, socket) => {
  const body = req.headers["x-forwarded-proto"] || "";
  socket.write(
    "HTTP/1.1 200 OK\\r\\nContent-Type: text/plain\\r\\nContent-Length: " +
      Buffer.byteLength(body) +
      "\\r\\n\\r\\n" +
      body
  );
  socket.end();
  server.close();
});
server.listen(${container_port}, "0.0.0.0");
setTimeout(() => process.exit(0), 15000).unref();
EOF

  docker exec -d "ddev-${PROJNAME}-web" node "/var/www/html/.t3-xfp-probe.js"
  sleep 1

  run curl -sk --http1.1 --max-time 5 \
    --resolve "${PROJNAME}.ddev.site:${https_port}:127.0.0.1" \
    -H "Connection: Upgrade" \
    -H "Upgrade: websocket" \
    -H "Sec-WebSocket-Version: 13" \
    -H "Sec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==" \
    "https://${PROJNAME}.ddev.site:${https_port}/ws"
  rm -f "${probe_script}"
  assert_success
  assert_output "https"
}

# T3 keeps pairings, server identity and its database in T3CODE_HOME, so that
# directory has to be on the project's state volume, not on the container's
# writable layer that every recreate of the web container throws away.
assert_state_persists() {
  local state_dir="/mnt/assistant-t3"
  local marker="${state_dir}/persistence-marker"

  run docker volume inspect --format '{{.Name}}' "${STATE_VOLUME}"
  assert_success
  assert_output "${STATE_VOLUME}"

  run ddev exec findmnt -n -o TARGET,FSTYPE -T "${state_dir}"
  assert_success
  assert_output --regexp "^${state_dir}[[:space:]]"
  refute_output --partial "overlay"

  # Write as the web container user, the user "ddev t3 start" runs as.
  run ddev exec bash -c "echo kept > '${marker}'"
  assert_success
  run ddev restart -y
  assert_success
  run ddev exec cat "${marker}"
  assert_success
  assert_output "kept"
}

# T3 saves settings.json by creating a temp file beside the symlink target, so
# the directory the link resolves to has to be writable inside the container.
assert_settings_link_writable() {
  local settings_link="/mnt/assistant-t3/userdata/settings.json"

  run ddev exec bash -c "readlink -f '${settings_link}'"
  assert_success
  assert_output "/var/www/html/.ddev/t3/settings.json"
  run ddev exec mktemp /var/www/html/.ddev/t3/settings.json.XXXXXX
  assert_success
  ddev exec rm -f "${output}"
}

# Starts T3, then checks that the directly published port answers HTTP on the host
# rather than only inside the web container.
assert_direct_port_answers() {
  local direct_port="${1}"
  local t3_pid status=""

  ddev t3 start > "${TESTDIR}/t3-direct.log" 2>&1 &
  t3_pid=$!

  for _ in $(seq 1 30); do
    status="$(curl -s -o /dev/null -w '%{http_code}' --max-time 2 "http://127.0.0.1:${direct_port}" || true)"
    [ "${status}" != "000" ] && [ -n "${status}" ] && break
    sleep 2
  done

  kill "${t3_pid}" 2>/dev/null || true
  wait "${t3_pid}" 2>/dev/null || true
  ddev exec bash -c "pkill -f 't3 serve'" >/dev/null 2>&1 || true

  if [ "${status}" = "000" ] || [ -z "${status}" ]; then
    fail "T3 did not answer on http://127.0.0.1:${direct_port}: $(cat "${TESTDIR}/t3-direct.log")"
  fi
}

# Starts T3, then checks the T3CODE_TELEMETRY_ENABLED value in the environment
# of the process "ddev t3 start" runs.
assert_t3_telemetry() {
  local expected="${1}"
  local t3_pid environ=""

  ddev t3 start > "${TESTDIR}/t3-telemetry.log" 2>&1 &
  t3_pid=$!

  for _ in $(seq 1 30); do
    environ="$(ddev exec 'pid="$(pgrep -f "^node .*t3 serve" | head -n 1)"; [ -n "${pid}" ] && tr "\0" "\n" < "/proc/${pid}/environ"' 2>/dev/null || true)"
    [ -n "${environ}" ] && break
    sleep 1
  done

  kill "${t3_pid}" 2>/dev/null || true
  wait "${t3_pid}" 2>/dev/null || true
  ddev exec bash -c "pkill -f 't3 serve'" >/dev/null 2>&1 || true
  # T3 takes a few seconds to stop, and the next start must not find it.
  for _ in $(seq 1 15); do
    ddev exec 'pgrep -f "^node .*t3 serve"' >/dev/null 2>&1 || break
    sleep 1
  done

  if [ -z "${environ}" ]; then
    fail "T3 did not start: $(cat "${TESTDIR}/t3-telemetry.log")"
  fi
  run grep -x "T3CODE_TELEMETRY_ENABLED=${expected}" <<<"${environ}"
  assert_success
}

expected_ports_for_project() {
  local project_name="${1}"
  local hash offset http_port https_port

  hash="$(printf '%s' "${project_name}" | cksum | awk '{print $1}')"
  offset="$(( (hash % 4500) * 2 ))"
  http_port="$(( 20000 + offset ))"
  https_port="$(( http_port + 1 ))"
  printf '%s %s %s\n' "${http_port}" "${https_port}" "$(( 10000 + offset ))"
}

teardown() {
  set -eu -o pipefail
  ddev delete -Oy "${PROJNAME}" >/dev/null 2>&1
  docker volume rm "${STATE_VOLUME}" >/dev/null 2>&1 || true
  # Persist TESTDIR if running inside GitHub Actions. Useful for uploading test result artifacts
  # See example at https://github.com/ddev/github-action-add-on-test#preserving-artifacts
  if [ -n "${GITHUB_ENV:-}" ]; then
    [ -e "${GITHUB_ENV:-}" ] && echo "TESTDIR=${HOME}/tmp/${PROJNAME}" >> "${GITHUB_ENV}"
  else
    [ "${TESTDIR}" != "" ] && rm -rf "${TESTDIR}"
  fi
}

# Starts T3 in the background and waits until it answers through ddev-router.
start_t3_in_background() {
  local https_port="${1}"
  local status=""

  ddev t3 start > "${TESTDIR}/t3-background.log" 2>&1 &
  T3_BACKGROUND_PID=$!

  for _ in $(seq 1 45); do
    status="$(curl -s -o /dev/null -w '%{http_code}' --max-time 3 "https://${PROJNAME}.ddev.site:${https_port}/.well-known/t3/environment" || true)"
    [ "${status}" = "200" ] && return 0
    sleep 2
  done

  stop_t3_in_background
  fail "T3 did not answer on https://${PROJNAME}.ddev.site:${https_port}: $(cat "${TESTDIR}/t3-background.log")"
}

stop_t3_in_background() {
  kill "${T3_BACKGROUND_PID}" 2>/dev/null || true
  wait "${T3_BACKGROUND_PID}" 2>/dev/null || true
  ddev exec bash -c "pkill -f 't3 serve'" >/dev/null 2>&1 || true
}

environment_id() {
  local https_port="${1}"

  curl -sS --max-time 5 "https://${PROJNAME}.ddev.site:${https_port}/.well-known/t3/environment" \
    | sed -n 's/.*"environmentId":"\([^"]*\)".*/\1/p'
}

@test "install from directory" {
  set -eu -o pipefail
  mkdir -p .ddev
  cat > .ddev/.env.assistant-t3 <<'EOF'
ASSISTANT_T3_VERSION=latest
ASSISTANT_T3_HTTP_PORT=21000
ASSISTANT_T3_HTTPS_PORT=21001
ASSISTANT_T3_CONTAINER_PORT=3774
EOF
  echo "# ddev add-on get ${DIR} with project ${PROJNAME} in $(pwd)" >&3
  run ddev add-on get "${DIR}"
  assert_success
  run ddev restart -y
  assert_success
  # DDEV's custom configuration check must not list the generated files.
  # "ddev restart" prints it only in interactive mode, so run the check itself.
  run ddev utility check-custom-config
  assert_success
  refute_output --partial "assistant-t3.yaml"
  refute_output --partial "Dockerfile.assistant-t3"
  read -r _ _ expected_direct_port < <(expected_ports_for_project "${PROJNAME}")
  health_checks 21000 21001 3774 127.0.0.1 "${expected_direct_port}"

  # T3's telemetry stays off unless the project turns it on. The .env file
  # above predates the setting, so this also covers projects that upgrade.
  run grep -x "ASSISTANT_T3_TELEMETRY_ENABLED=false" ".ddev/.env.assistant-t3"
  assert_success
  assert_t3_telemetry false
  run ddev dotenv set .ddev/.env.assistant-t3 --assistant-t3-telemetry-enabled=true
  assert_success
  assert_t3_telemetry true

  # "ddev t3 start" refuses a Node.js version outside the engines field of the
  # installed t3 package. Raising it in place checks that without a rebuild.
  run ddev exec npm root --global
  assert_success
  run ddev exec bash -c "cd '${output}/t3' && sudo npm pkg set 'engines.node=>=99'"
  assert_success
  run ddev t3 start
  assert_failure
  assert_output --partial "needs Node.js >=99, but the web container has v"
  refute_output --partial "Starting T3"
}

# T3 prints pairing links with the web container's IP, which changes when DDEV
# recreates the container. "ddev t3 pair" must put the token on the project URL
# through ddev-router instead, and that URL must reach the same T3 environment,
# WebSocket included, after a restart. Direct publishing is off, so nothing
# here can pass through the direct port.
@test "pair uses the project URL" {
  set -eu -o pipefail
  local https_port=21001 pairing_base first_environment_id

  mkdir -p .ddev
  cat > .ddev/.env.assistant-t3 <<'EOF'
ASSISTANT_T3_VERSION=latest
ASSISTANT_T3_HTTP_PORT=21000
ASSISTANT_T3_HTTPS_PORT=21001
ASSISTANT_T3_DIRECT_BIND_ADDRESS=
EOF
  run ddev add-on get "${DIR}"
  assert_success
  run ddev restart -y
  assert_success
  pairing_base="https://${PROJNAME}.ddev.site:${https_port}"

  # "install from release" shares health_checks, so the pair command's help
  # and start hints are checked here.
  run ddev t3 help
  assert_success
  assert_output --partial "ddev t3 pair"
  run timeout 20s ddev t3 start
  assert_failure 124
  assert_output --partial 'run "ddev t3 pair"'
  ddev exec bash -c "pkill -f 't3 serve'" >/dev/null 2>&1 || true

  # Bad options fail before T3 is involved.
  run ddev t3 pair --base-url "http://example.test/path"
  assert_failure
  assert_output --partial "--base-url must look like"
  run ddev t3 pair --unknown
  assert_failure
  assert_output --partial "unknown pair option '--unknown'"

  # Without a running server, "t3 pair" fails and the command says why.
  run ddev t3 pair
  assert_failure
  assert_output --partial "If T3 is not running"

  start_t3_in_background "${https_port}"

  run ddev t3 pair --ttl 10m --label bats
  assert_success
  assert_output --partial "Pairing URL: ${pairing_base}/pair#token="
  assert_output --partial "App link: t3code://pair?pairingUrl=https%3A%2F%2F${PROJNAME}.ddev.site%3A${https_port}%2Fpair%23token%3D"
  assert_output --regexp "Token: [A-Z0-9]+"
  assert_output --partial "Expires: "
  assert_output --partial "The app saves ${pairing_base} and"
  refute_output --regexp "https?://(172|10|192\.168)\."

  run ddev t3 pair --base-url "http://laptop.example.ts.net:12345/"
  assert_success
  assert_output --partial "Pairing URL: http://laptop.example.ts.net:12345/pair#token="
  assert_output --partial "pairingUrl=http%3A%2F%2Flaptop.example.ts.net%3A12345%2Fpair%23token%3D"

  # The pairing page and the WebSocket endpoint answer through ddev-router.
  # Without a credential T3 itself refuses the upgrade with 401, so a 401 from
  # T3's auth, not a 502 or 404 from the router, shows the upgrade got through.
  run curl -sS -o /dev/null -w '%{http_code}' --max-time 5 "${pairing_base}/pair"
  assert_success
  assert_output "200"
  run curl -sS -i --max-time 5 --http1.1 \
    -H 'Connection: Upgrade' -H 'Upgrade: websocket' \
    -H 'Sec-WebSocket-Version: 13' -H 'Sec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==' \
    "${pairing_base}/ws?orchestrationProtocol=2"
  assert_output --partial "401 Unauthorized"
  assert_output --partial "auth_invalid"

  first_environment_id="$(environment_id "${https_port}")"
  [ -n "${first_environment_id}" ] || fail "no environmentId from ${pairing_base}"
  stop_t3_in_background

  # A saved connection is the URL plus the environment it paired with; both
  # have to survive the web container being recreated.
  run ddev restart -y
  assert_success
  start_t3_in_background "${https_port}"
  run environment_id "${https_port}"
  assert_success
  assert_output "${first_environment_id}"
  run ddev t3 pair
  assert_success
  assert_output --partial "Pairing URL: ${pairing_base}/pair#token="
  stop_t3_in_background
}

# An empty ASSISTANT_T3_DIRECT_BIND_ADDRESS turns direct publishing off, leaving
# only the ddev-router ports.
@test "install with direct publishing disabled" {
  set -eu -o pipefail
  mkdir -p .ddev
  cat > .ddev/.env.assistant-t3 <<'EOF'
ASSISTANT_T3_VERSION=latest
ASSISTANT_T3_HTTP_PORT=21000
ASSISTANT_T3_HTTPS_PORT=21001
ASSISTANT_T3_CONTAINER_PORT=3774
ASSISTANT_T3_DIRECT_BIND_ADDRESS=
EOF
  echo "# ddev add-on get ${DIR} with project ${PROJNAME} in $(pwd)" >&3
  run ddev add-on get "${DIR}"
  assert_success
  run ddev restart -y
  assert_success
  health_checks 21000 21001 3774
}

@test "install with remote access enabled" {
  set -eu -o pipefail
  mkdir -p .ddev
  cat > .ddev/.env.assistant-t3 <<'EOF'
ASSISTANT_T3_VERSION=latest
ASSISTANT_T3_HTTP_PORT=21000
ASSISTANT_T3_HTTPS_PORT=21001
ASSISTANT_T3_CONTAINER_PORT=3774
ASSISTANT_T3_DIRECT_BIND_ADDRESS=0.0.0.0
ASSISTANT_T3_DIRECT_PORT=11000
EOF
  echo "# ddev add-on get ${DIR} with project ${PROJNAME} in $(pwd)" >&3
  run ddev add-on get "${DIR}"
  assert_success
  run ddev restart -y
  assert_success
  health_checks 21000 21001 3774 0.0.0.0 11000
}

# Binding several host addresses at once is what keeps a project usable both
# locally and over Tailscale, so the loopback binding has to survive alongside
# a second one. 127.0.0.2 stands in for the second address because the whole
# 127.0.0.0/8 range is bindable on the Linux runners; macOS only has 127.0.0.1.
@test "install with several direct bind addresses" {
  set -eu -o pipefail
  mkdir -p .ddev
  cat > .ddev/.env.assistant-t3 <<'EOF'
ASSISTANT_T3_VERSION=latest
ASSISTANT_T3_HTTP_PORT=21000
ASSISTANT_T3_HTTPS_PORT=21001
ASSISTANT_T3_CONTAINER_PORT=3774
ASSISTANT_T3_DIRECT_BIND_ADDRESS=127.0.0.1,127.0.0.2
ASSISTANT_T3_DIRECT_PORT=11000
EOF
  echo "# ddev add-on get ${DIR} with project ${PROJNAME} in $(pwd)" >&3
  run ddev add-on get "${DIR}"
  assert_success
  run ddev restart -y
  assert_success
  health_checks 21000 21001 3774 "127.0.0.1 127.0.0.2" 11000
}

@test "remote access rejects an invalid bind address" {
  set -eu -o pipefail
  mkdir -p .ddev
  cat > .ddev/.env.assistant-t3 <<'EOF'
ASSISTANT_T3_DIRECT_BIND_ADDRESS=127.0.0.1,laptop.tailnet.ts.net
EOF
  run ddev add-on get "${DIR}"
  assert_failure
  assert_output --partial "ASSISTANT_T3_DIRECT_BIND_ADDRESS entries must be an IPv4 address"
  assert_file_not_exists ".ddev/docker-compose.assistant-t3.yaml"
}

# Seeds the state volume before the add-on mounts it, as the web container user.
seed_state_volume() {
  local script="$1"
  local web_uid web_gid

  web_uid="$(ddev exec id -u)"
  web_gid="$(ddev exec id -g)"
  run docker run --rm -v "${STATE_VOLUME}:/state" busybox:1.36 sh -c "${script} && chown -R '${web_uid}:${web_gid}' /state"
  assert_success
}

# Earlier versions kept T3's home in <volume>/<project>. The first start after
# the upgrade moves it to the volume root, so devices stay paired. Running "t3"
# in a shell first puts a runtime at the root before the move. Naming an entry
# like the project checks that the move survives that collision.
@test "upgrade moves state out of the project directory" {
  set -eu -o pipefail
  local old="/state/${PROJNAME}"

  seed_state_volume "
    mkdir -p '${old}/userdata' '${old}/${PROJNAME}' '${old}/runtime/versions/0.0.0-legacy' &&
    ln -s /var/www/html/.ddev/t3/settings.json '${old}/userdata/settings.json' &&
    echo kept > '${old}/userdata/legacy-marker' &&
    echo nested > '${old}/${PROJNAME}/nested-marker'"

  run ddev add-on get "${DIR}"
  assert_success
  run ddev restart -y
  assert_success
  run ddev exec bash -lc "t3 --version"
  assert_success

  run timeout 20s ddev t3 start
  assert_failure 124
  assert_output --partial "moving T3 state from /mnt/assistant-t3/${PROJNAME} to /mnt/assistant-t3"
  assert_output --partial "Starting T3 in the web container"

  run ddev exec cat /mnt/assistant-t3/userdata/legacy-marker
  assert_success
  assert_output "kept"
  run ddev exec cat "/mnt/assistant-t3/${PROJNAME}/nested-marker"
  assert_success
  assert_output "nested"
  run ddev exec test -e /mnt/assistant-t3/runtime/versions/0.0.0-legacy
  assert_failure
  run ddev exec test -e /mnt/assistant-t3/.assistant-t3-migrating
  assert_failure
}

# When T3 already wrote new state at the volume root, for example through
# "t3 serve" in a shell, the start must stop instead of silently picking the
# new state. Deleting one copy, as the message says, finishes the move.
@test "upgrade stops when old and new state both exist" {
  set -eu -o pipefail
  local old="/state/${PROJNAME}"

  seed_state_volume "
    mkdir -p '${old}/userdata' /state/userdata &&
    ln -s /var/www/html/.ddev/t3/settings.json '${old}/userdata/settings.json' &&
    echo old > '${old}/userdata/marker' &&
    echo '{}' > /state/userdata/settings.json &&
    echo new > /state/userdata/marker"

  run ddev add-on get "${DIR}"
  assert_success
  run ddev restart -y
  assert_success

  run timeout 60s ddev t3 start
  assert_failure 1
  assert_output --partial "/mnt/assistant-t3/userdata already exists, so the old T3 state"
  refute_output --partial "Starting T3"
  run ddev exec cat /mnt/assistant-t3/userdata/marker
  assert_success
  assert_output "new"
  run ddev exec cat /mnt/assistant-t3/.assistant-t3-migrating/userdata/marker
  assert_success
  assert_output "old"

  # A second start still stops: the choice is the user's.
  run timeout 60s ddev t3 start
  assert_failure 1
  assert_output --partial "was not moved"

  run ddev exec rm -rf /mnt/assistant-t3/userdata
  assert_success
  run timeout 20s ddev t3 start
  assert_failure 124
  assert_output --partial "Starting T3 in the web container"
  run ddev exec cat /mnt/assistant-t3/userdata/marker
  assert_success
  assert_output "old"
  run ddev exec test -e /mnt/assistant-t3/.assistant-t3-migrating
  assert_failure
}

# A directory named like the project is only old state when it holds the
# settings link every earlier version created. Anything else stays in place.
@test "upgrade leaves a project-named directory without old state alone" {
  set -eu -o pipefail

  seed_state_volume "mkdir -p '/state/${PROJNAME}/versions' && echo keep > '/state/${PROJNAME}/versions/marker'"

  run ddev add-on get "${DIR}"
  assert_success
  run ddev restart -y
  assert_success

  run timeout 20s ddev t3 start
  assert_failure 124
  refute_output --partial "moving T3 state"
  run ddev exec cat "/mnt/assistant-t3/${PROJNAME}/versions/marker"
  assert_success
  assert_output "keep"
}

# post_install_actions generate most files, so DDEV only removes them through
# the add-on's removal_actions.
@test "removal deletes the generated files" {
  set -eu -o pipefail
  run ddev add-on get "${DIR}"
  assert_success
  assert_file_exists ".ddev/docker-compose.assistant-t3.yaml"

  run ddev add-on remove assistant-t3
  assert_success
  assert_file_not_exists ".ddev/commands/web/t3"
  assert_file_not_exists ".ddev/config.assistant-t3.yaml"
  assert_file_not_exists ".ddev/docker-compose.assistant-t3.yaml"
  assert_file_not_exists ".ddev/traefik/config/config.assistant-t3.yaml"
  assert_file_not_exists ".ddev/web-build/Dockerfile.assistant-t3"
  assert_file_exists ".ddev/.env.assistant-t3"
  assert_file_exists ".ddev/t3/settings.json"

  # Only the user settings stay behind.
  run find .ddev -name '*.assistant-t3*' ! -name .env.assistant-t3
  assert_success
  assert_output ""
}

# Like DDEV does for project_files, removal keeps a file once its
# #ddev-generated marker is gone.
@test "removal keeps generated files the user took over" {
  set -eu -o pipefail
  run ddev add-on get "${DIR}"
  assert_success
  sed -i.bak '/#ddev-generated/d' .ddev/config.assistant-t3.yaml
  rm -f .ddev/config.assistant-t3.yaml.bak

  run ddev add-on remove assistant-t3
  assert_success
  assert_file_exists ".ddev/config.assistant-t3.yaml"
  assert_file_not_exists ".ddev/traefik/config/config.assistant-t3.yaml"
  assert_file_not_exists ".ddev/web-build/Dockerfile.assistant-t3"
}

# bats test_tags=release
@test "install from release" {
  set -eu -o pipefail
  echo "# ddev add-on get ${GITHUB_REPO} with project ${PROJNAME} in $(pwd)" >&3
  run ddev add-on get "${GITHUB_REPO}"
  assert_success
  run ddev restart -y
  assert_success
  read -r expected_http_port expected_https_port expected_direct_port < <(expected_ports_for_project "${PROJNAME}")
  health_checks "${expected_http_port}" "${expected_https_port}" 3773 127.0.0.1 "${expected_direct_port}"
}
