ARG php="8.3"

## Base PHP images
FROM php:8.2-fpm-alpine@sha256:610fb770810bd22aaa08aa72a00f385042dae6f149078c0b9d65f130f6e757e4 AS php8.2
FROM php:8.3-fpm-alpine@sha256:459420eb7336c362f04cfc5a49ba89f89cc5dc20bce31c0cdc80cf7c218605c5 AS php8.3
FROM php:8.4-fpm-alpine@sha256:ac0640d15ef5955c61ad141e84707fc1a806770a42547407f56e6257eebe817e AS php8.4
FROM php:8.5-fpm-alpine@sha256:cb7b14ce4f380d9c3785a6a5c88fb1624026bdf6c907c5620605809cc541adc5 AS php8.5
FROM php:8.6-fpm-alpine@sha256:31d659619113bbf45ca69dfb04c7220f095c2b814d58ea373204aaa237eeb2a1 AS php8.6

## Helper images
FROM blackfire/blackfire:2026.11.1@sha256:b4e4ec50c6d5326752e77cb2681de63e1f79a86da36cd85838aee8d329ff9090 AS blackfire
FROM composer:2@sha256:5b2137f112f939a92788ceb5e55f54859d9dbf467a44037cf7760bdda949f365 AS composer
FROM mlocati/php-extension-installer:2@sha256:584fcc217b94a10187367552f6571cd8680ee4bf22bd752f1087a7d55e35e7de AS php-extension-installer

## Custom PHP image
# hadolint ignore=DL3006
FROM php${php}

ARG php=${php}
ARG php_enable_extensions="apcu bcmath brotli calendar ctype curl dom exif fileinfo ftp gd gettext iconv intl imagick json mbstring memcached mysqli mysqlnd opcache pcntl pdo pdo_mysql pdo_pgsql pdo_sqlite phar posix readline redis shmop simplexml soap sockets sqlite3 sysvmsg sysvsem sysvshm tokenizer xml xmlreader xmlwriter xsl zip"

HEALTHCHECK --interval=10s --start-period=90s CMD [ "sh", "-c", "netstat -ltn | grep -c :9000" ]

COPY context/ /

COPY --from=php-extension-installer /usr/bin/install-php-extensions /usr/bin

SHELL [ "/bin/ash", "-eo", "pipefail", "-c" ]

# The extension list must split into words.
# hadolint ignore=SC2086
RUN <<EOT
    set -eux
    apk add --no-cache bash=~5 git=~2 jq=~1 mariadb-client=~11 msmtp=~1 oniguruma-dev=~6 patch=~2 "poppler-utils>=24" unzip=~6 graphicsmagick=~1 sudo=~1 tini=~0
    docker-php-ext-install mbstring # Bootstrap mbstring extention for use by `install-php-extensions`
    if [ "${php}" = "8.6" ]; then
        # The stable PECL releases of apcu, imagick, memcache, memcached,
        # redis and xdebug do not build against PHP 8.6 yet. Use the redis
        # 6.4.0RC2 release candidate. Build the other extensions from
        # upstream commits that support PHP 8.6.
        for extension in apcu imagick memcached redis; do
            php_enable_extensions=$(echo " ${php_enable_extensions} " | sed "s/ ${extension} / /")
        done
        install-php-extensions ${php_enable_extensions} redis-6.4.0RC2 Imagick/imagick@892c82d3ae3cbdc88d7949e0bab089f64313ed86 websupport-sk/pecl-memcache@56bef9e138dacc4e3cc49a06e6ce33e35d277c1b
        # The apcu package.xml version (5.1.29-dev) makes `pecl` fail, and
        # memcached has a new configure question that `install-php-extensions`
        # does not expect. Build both with `docker-php-ext-install` instead.
        apk add --no-cache libmemcached-libs=~1
        apk add --no-cache --virtual .build-deps libmemcached-dev=~1 zlib-dev=~1
        mkdir -p /usr/src/apcu /usr/src/memcached
        curl -fsSL https://github.com/krakjoe/apcu/archive/5f76aa6322da038885e4eeb2b59f9708a4266206.tar.gz | tar -xz --strip-components=1 -C /usr/src/apcu
        curl -fsSL https://github.com/php-memcached-dev/php-memcached/archive/0b52d3657140750fa0eddd20cdbfc6edc8fbdadd.tar.gz | tar -xz --strip-components=1 -C /usr/src/memcached
        docker-php-ext-configure /usr/src/memcached --disable-memcached-igbinary --disable-memcached-msgpack --enable-memcached-json --disable-memcached-protocol --enable-memcached-sasl --enable-memcached-session
        docker-php-ext-install /usr/src/apcu /usr/src/memcached
        apk del .build-deps
        rm -rf /usr/src/apcu /usr/src/memcached
        IPE_DONT_ENABLE=1 install-php-extensions blackfire xdebug/xdebug@61a5212380bbd6f4f173ac4b869ba43fc8f5168f
    else
        install-php-extensions ${php_enable_extensions}
        if [ "${php}" = "8.5" ]; then install-php-extensions websupport-sk/pecl-memcache@main; fi
        if [ "${php}" != "8.5" ]; then install-php-extensions memcache; fi
        IPE_DONT_ENABLE=1 install-php-extensions blackfire xdebug
    fi
    adduser -H -D -S -G wheel -u 501 machost
    adduser -H -D -S -G wheel -u 1000 linuxhost
EOT

COPY --from=blackfire /usr/local/bin/blackfire /usr/bin
COPY --from=composer /usr/bin/composer /usr/bin

# endoflife.date answers 404 for a PHP version that is not released yet.
# Then the support and end-of-life dates are null and no warnings show.
RUN <<EOT
    status=$(curl -sS -o /tmp/eol.json -w '%{http_code}' "https://endoflife.date/api/php/${php}.json")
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
