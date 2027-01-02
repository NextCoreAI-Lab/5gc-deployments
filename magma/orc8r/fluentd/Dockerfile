# Based on official orc8r/cloud/docker/fluentd/Dockerfile.
# Installs a pre-resolved, Ruby 2.7.5-compatible gem closure offline (--local):
# RubyGems 3.1.6 in fluent/fluentd:v1.14.6-debian-1.0 otherwise walks hundreds of
# Ruby >= 3.x excon/faraday/multi_json versions one HTTP request at a time.
FROM fluent/fluentd:v1.14.6-debian-1.0
USER root
COPY gems/ /tmp/fluent_gems/
RUN gem install --local --ignore-dependencies --no-document /tmp/fluent_gems/*.gem && \
    rm -rf /tmp/fluent_gems
USER fluent
