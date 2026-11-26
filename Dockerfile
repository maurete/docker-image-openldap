# remco has no prebuilt arm64 release, so we build it from source
FROM golang:1 AS remco-build
ARG TARGETARCH
ARG REMCO_VERSION=fd1952fa10a06f33bc09c69faf3b1b4ebbc66de2
WORKDIR /src
RUN git init -q . \
    && git remote add origin https://github.com/HeavyHorst/remco.git \
    && git fetch --depth 1 origin ${REMCO_VERSION} \
    && git checkout -q FETCH_HEAD \
    # remco's go.mod lags behind security fixes; bump the modules trivy flags
    && go get \
        github.com/go-jose/go-jose/v4@latest \
        github.com/klauspost/compress@latest \
        golang.org/x/crypto@latest \
        golang.org/x/net@latest \
        golang.org/x/text@latest \
        google.golang.org/grpc@latest \
    && go mod tidy \
    && CGO_ENABLED=0 GOOS=linux GOARCH=${TARGETARCH} \
        go build -o /out/remco ./cmd/remco

FROM debian:13-slim

# default env vars

# admin CN => dn: cn=%%ADMIN_CN%%,%%DOMAIN_DN%%
ENV LDAP_ADMIN_CN="admin"
# password for cn=%%ADMIN_DN%%,%%DOMAIN_DN%%. No default on purpose: setup
# refuses to start without it, rather than silently standing up a directory
# with a well-known admin/admin credential.
ENV LDAP_ADMIN_PASSWORD=""
# password for cn=admin,cn=config
ENV LDAP_CONFIG_PASSWORD="${LDAP_ADMIN_PASSWORD}"
# domain name (example.org)
ENV LDAP_DOMAIN=""
# olcDbAccess attribute for domain entry (newline-separated)
ENV LDAP_DOMAIN_ACCESS="{0}to attrs=userPassword by self write by anonymous auth by * none\n{1}to attrs=shadowLastChange by self write by * read\n{2}to * by * read"
# domain DN (dc=example,dc=org)
ENV LDAP_DOMAIN_DN=""
# olcDbIndex attribute for domain entry (newline-separated)
ENV LDAP_DOMAIN_INDEX="cn,uid eq\nmember,memberUid eq\nobjectClass eq\nuidNumber,gidNumber eq"
# domain OUs (space-separated)
ENV LDAP_DOMAIN_OUS="People Alias Group"
# olcLimits attribute for domain entry (newline-separated)
ENV LDAP_DOMAIN_LIMITS=""
# enable memberOf module
ENV LDAP_MEMBEROF="true"
# space-separated list of schemas to load
ENV LDAP_SCHEMAS="core cosine inetorgperson misc nis"

# install apt packages

RUN export DEBIAN_FRONTEND=noninteractive \
    && apt-get update \
    # pick up security updates newer than the debian:13-slim base
    && apt-get upgrade -y \
    && apt-get install -y --no-install-recommends slapd ldap-utils procps \
    && apt-get clean \
    && rm -rf /var/lib/apt/lists/* /tmp/* /var/tmp/*

# copy default contents to init directories

RUN mkdir -p /var/lib/openldap-init/schema /var/lib/openldap-init/slapd.d /var/lib/openldap-init/ldap \
    && cp -a /etc/ldap/schema/. /var/lib/openldap-init/schema/ \
    && cp -a /etc/ldap/slapd.d/. /var/lib/openldap-init/slapd.d/ \
    && cp -a /var/lib/ldap/. /var/lib/openldap-init/ldap/ \
    && mkdir -p /var/backups/ldap

# remco, startup, local files

COPY --chmod=0755 entrypoint.sh /entrypoint.sh
COPY --chmod=0755 start.d/ /start.d/
COPY etc/ /etc/
COPY --chmod=0755 usr/local/bin/ /usr/local/bin/
COPY --chmod=0755 usr/local/sbin/ /usr/local/sbin/
COPY --from=remco-build --chmod=0755 /out/remco /usr/local/bin/remco

# docker runtime parameters

EXPOSE 389

VOLUME ["/etc/ldap/schema", "/etc/ldap/slapd.d", "/var/lib/ldap", "/var/backups/ldap"]

# Runs the readiness check by default; for Kubernetes, wire
# /usr/local/bin/ldap_alive and /usr/local/bin/ldap_ready as
# separate exec probes instead.
HEALTHCHECK --interval=30s --timeout=5s --start-period=30s --retries=3 \
    CMD ["/usr/local/bin/ldap_ready"]

ENTRYPOINT [ "/entrypoint.sh" ]

# log level info:
CMD ["slapd", "-d", "32768", "-u", "openldap", "-g", "openldap"]
