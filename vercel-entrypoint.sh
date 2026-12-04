#!/bin/bash
set -eu

java_pid=
nginx_pid=

cleanup() {
  if [[ -n $nginx_pid ]]; then kill "$nginx_pid" 2>/dev/null || true; fi
  if [[ -n $java_pid ]]; then kill "$java_pid" 2>/dev/null || true; fi
  wait || true
}

trap cleanup EXIT
trap 'exit 143' TERM
trap 'exit 130' INT

/opt/java/openjdk/bin/java \
  -XX:TieredStopAtLevel=1 \
  -XX:MaxRAMPercentage=75.0 \
  -XX:+ExitOnOutOfMemoryError \
  -jar /app/app.jar \
  --server.port=8081 &
java_pid=$!

spring_is_ready() (
  exec 3<>/dev/tcp/127.0.0.1/8081 &&
    printf 'GET /api/public/health HTTP/1.1\r\nHost: localhost\r\nConnection: close\r\n\r\n' >&3 &&
    read -r -t 1 protocol status _ <&3 &&
    [[ $protocol == HTTP/1.1 && $status == 200 ]]
)

deadline=$((SECONDS + 60))
until spring_is_ready 2>/dev/null; do
  if ! kill -0 "$java_pid" 2>/dev/null; then
    echo 'Spring exited before becoming ready.' >&2
    exit 1
  fi
  if (( SECONDS >= deadline )); then
    echo 'Spring did not respond to its health check within 60 seconds.' >&2
    exit 1
  fi
  sleep 0.25
done

echo "Spring responded to its health check after ${SECONDS}s. Starting nginx."
/usr/sbin/nginx -c /app/vercel-nginx.conf -g 'daemon off;' &
nginx_pid=$!

exit_status=0
wait -n "$java_pid" "$nginx_pid" || exit_status=$?
echo "Spring or nginx stopped (exit status: $exit_status)." >&2
exit "$((exit_status == 0 ? 1 : exit_status))"
