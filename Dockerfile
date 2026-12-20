ARG php="8.3"

## Base PHP images
FROM php:8.2-fpm-alpine@sha256:0cad9404714c2d05ec0e185d7af505c8f42f8a19cb44da50487302ee56e3faaa AS php8.2
FROM php:8.3-fpm-alpine@sha256:2034c02a428d1d63db405617ee61a5c2d8562fbecd4b05782c6324c87f2d2939 AS php8.3
FROM php:8.4-fpm-alpine@sha256:d17ceb771c11fd5d5afa8c5a520224a0dc21fa9ed86800e5d7d0b5dd53305a8f AS php8.4
FROM php:8.5-fpm-alpine@sha256:5773ad51c021843cfb14c27c52b65ac090eb246ff49e46431379dee1b4cefe9c AS php8.5
FROM php:8.6-fpm-alpine@sha256:e4efdf7a8eb7a3be7eda712b3d9d91a428adad5fff5dbd32eb8e24b9e3186696 AS php8.6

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

SHELL [ "/bin/ash", "-eo", "pipefail", "-c" ]

# The extension list must split into words.
# hadolint ignore=SC2086
RUN <<EOT
    set -eux
    # `install-php-extensions` sets its own curl flags, and they do not retry
    # TLS errors. The Blackfire download fails now and then because of such
    # errors, so run the Blackfire and Xdebug install again if it fails.
    retry() { for attempt in 1 2 3; do "$@" && return 0; echo "Attempt ${attempt} failed: $*"; sleep 10; done; return 1; }
    curl_flags="--retry 5 --retry-all-errors"
    apk add --no-cache bash=~5 git=~2 jq=~1 mariadb-client=~11 msmtp=~1 oniguruma-dev=~6 patch=~2 "poppler-utils>=24" unzip=~6 graphicsmagick=~1 sudo=~1 tini=~0
    docker-php-ext-install mbstring # Bootstrap mbstring extention for use by `install-php-extensions`
    if [ "${php}" = "8.6" ]; then
        # The PHP 8.6 image has no PEAR, and pear.php.net serves an empty
        # install-pear-nozlib.phar. Install PEAR from its GitHub repository
        # so that `install-php-extensions` finds `pecl`.
        curl ${curl_flags} -fsSL -o /tmp/install-pear-nozlib.phar https://raw.githubusercontent.com/pear/pearweb_phars/72aa5f771f56aaf826641b21159453f993e44450/install-pear-nozlib.phar
        php -n -dshort_open_tag=0 -dopen_basedir= -dmemory_limit=-1 /tmp/install-pear-nozlib.phar -d "$(php-config --prefix)/lib/php" -b "$(php-config --prefix)/bin"
        rm /tmp/install-pear-nozlib.phar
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
        curl ${curl_flags} -fsSL https://github.com/krakjoe/apcu/archive/5f76aa6322da038885e4eeb2b59f9708a4266206.tar.gz | tar -xz --strip-components=1 -C /usr/src/apcu
        curl ${curl_flags} -fsSL https://github.com/php-memcached-dev/php-memcached/archive/0b52d3657140750fa0eddd20cdbfc6edc8fbdadd.tar.gz | tar -xz --strip-components=1 -C /usr/src/memcached
        docker-php-ext-configure /usr/src/memcached --disable-memcached-igbinary --disable-memcached-msgpack --enable-memcached-json --disable-memcached-protocol --enable-memcached-sasl --enable-memcached-session
        docker-php-ext-install /usr/src/apcu /usr/src/memcached
        apk del .build-deps
        rm -rf /usr/src/apcu /usr/src/memcached
        retry env IPE_DONT_ENABLE=1 install-php-extensions blackfire xdebug/xdebug@61a5212380bbd6f4f173ac4b869ba43fc8f5168f
    else
        install-php-extensions ${php_enable_extensions}
        if [ "${php}" = "8.5" ]; then install-php-extensions websupport-sk/pecl-memcache@main; fi
        if [ "${php}" != "8.5" ]; then install-php-extensions memcache; fi
        retry env IPE_DONT_ENABLE=1 install-php-extensions blackfire xdebug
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
