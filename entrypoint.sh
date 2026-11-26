#!/bin/bash
set -e

# From https://github.com/dinkel/docker-openldap/blob/master/entrypoint.sh:
# When not limiting the open file descriptors limit, the memory consumption of
# slapd is absurdly high. See https://github.com/docker/docker/issues/8231
ulimit -n 1024

/usr/local/bin/remco -onetime -config /etc/remco/config.toml
run-parts -v /start.d
exec "${@}"
