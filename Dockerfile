ARG php="8.3"

## Base PHP images
FROM php:8.2-fpm-alpine@sha256:0cad9404714c2d05ec0e185d7af505c8f42f8a19cb44da50487302ee56e3faaa AS php8.2
FROM php:8.3-fpm-alpine@sha256:8cc9700b362a7bf73b510dfa71cae2dd51aafc5899b2a05f12eda316c48c9a06 AS php8.3
FROM php:8.4-fpm-alpine@sha256:ff9e382560ae37f74671aacae0803d72bb60604a6b06e196be4adc3bf80a9b5c AS php8.4
FROM php:8.5-fpm-alpine@sha256:63f9ff562ce08e04f67ea19cf55d278e27a2995d0b452528f339627a74af2c7f AS php8.5

## Helper images
FROM blackfire/blackfire:2026.12.1@sha256:ffaaaaa883c9c5bb3b3e61e822d3c8836368ae021848bae709db877043d2cf43 AS blackfire
FROM composer:2@sha256:7300b1d7254fa3d1db0d6b30f006f7898fc768f28db6720607cb66e59566032f AS composer
FROM mlocati/php-extension-installer:2@sha256:584fcc217b94a10187367552f6571cd8680ee4bf22bd752f1087a7d55e35e7de AS php-extension-installer

## Custom PHP image
# hadolint ignore=DL3006
FROM php${php}

ARG php=${php}
ARG php_enable_extensions="apcu bcmath brotli calendar ctype curl dom exif fileinfo ftp gd gettext iconv intl imagick json mbstring memcached mysqli mysqlnd opcache pcntl pdo pdo_mysql pdo_pgsql pdo_sqlite phar posix readline redis shmop simplexml soap sockets sqlite3 sysvmsg sysvsem sysvshm tokenizer xml xmlreader xmlwriter xsl zip"

HEALTHCHECK --interval=10s --start-period=90s CMD [ "sh", "-c", "netstat -ltn | grep -c :9000" ]

COPY context/ /

COPY --from=php-extension-installer /usr/bin/install-php-extensions /usr/bin

RUN <<EOT
    set -eux
    # `install-php-extensions` sets its own curl flags, and they do not retry
    # TLS errors. The Blackfire download fails now and then because of such
    # errors, so run the Blackfire and Xdebug install again if it fails.
    retry() { for attempt in 1 2 3; do "$@" && return 0; echo "Attempt ${attempt} failed: $*"; sleep 10; done; return 1; }
    apk add --no-cache bash=~5 git=~2 jq=~1 mariadb-client=~11 msmtp=~1 patch=~2 "poppler-utils>=24" unzip=~6 graphicsmagick=~1 sudo=~1 tini=~0
    install-php-extensions ${php_enable_extensions}
    if [ "${php}" = "8.5" ]; then install-php-extensions websupport-sk/pecl-memcache@main; fi
    if [ "${php}" != "8.5" ]; then install-php-extensions memcache; fi
    retry env IPE_DONT_ENABLE=1 install-php-extensions blackfire xdebug
    adduser -H -D -S -G wheel -u 501 machost
    adduser -H -D -S -G wheel -u 1000 linuxhost
EOT

COPY --from=blackfire /usr/local/bin/blackfire /usr/bin
COPY --from=composer /usr/bin/composer /usr/bin

SHELL [ "/bin/ash", "-eo", "pipefail", "-c" ]

# endoflife.date answers 404 for a PHP version that is not released yet.
# Then the support and end-of-life dates are null and no warnings show.
RUN <<EOT
    status=$(curl --retry 5 --retry-all-errors -sS -o /tmp/eol.json -w '%{http_code}' "https://endoflife.date/api/php/${php}.json")
    if [ "${status}" = "404" ]; then echo '{}' > /tmp/eol.json; elif [ "${status}" != "200" ]; then exit 1; fi
    jq '{support,eol,lts}' /tmp/eol.json > /etc/eol.json
    rm /tmp/eol.json
EOT

ARG workdir=/var/www
WORKDIR "${workdir}"

ENV COMPOSER_CACHE_DIR="/tmp/composer-cache"
ENV PATH="${workdir}/vendor/bin:${PATH}"
ENV PHP_DOCUMENT_ROOT="${workdir}/web"
ENV PHP_SENDMAIL_PATH="/usr/bin/msmtp --read-recipients --read-envelope-from"

ENTRYPOINT [ "/sbin/tini", "--", "php-fpm-entrypoint" ]
CMD [ "php-fpm" ]
