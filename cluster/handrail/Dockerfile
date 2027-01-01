# Built from the root of the repository, like the other images:
#   docker build -f cluster/handrail/Dockerfile .
# To release a change, raise the appVersion in ../helm/handrail/Chart.yaml.
ARG RUBY_IMAGE=ruby:3.4.13-slim-trixie
ARG KUBECTL_IMAGE=registry.k8s.io/kubectl:v1.37.4

FROM ${KUBECTL_IMAGE} AS kubectl

FROM ${RUBY_IMAGE} AS base
WORKDIR /app
ENV BUNDLE_PATH=/gems BUNDLE_FROZEN=true RAILS_ENV=production LANG=C.UTF-8
RUN apt-get update -q && \
    apt-get install -y -q --no-install-recommends openssh-client && \
    rm -rf /var/lib/apt/lists/* && \
    useradd --uid 1000 --no-create-home --home-dir /tmp handrail  # ssh refuses to run as a user without a name
COPY --from=kubectl /bin/kubectl /usr/local/bin/kubectl

FROM base AS build
RUN apt-get update -q && apt-get install -y -q --no-install-recommends build-essential libyaml-dev
COPY cluster/handrail/Gemfile cluster/handrail/Gemfile.lock ./
RUN BUNDLE_WITHOUT=test bundle install --quiet --jobs 4 && rm -rf /gems/ruby/*/cache

# With the gems for the tests, see bin/test
FROM build AS test
RUN bundle install --quiet --jobs 4
ENV RAILS_ENV=test

FROM build AS assets
COPY cluster/handrail/ ./
RUN BUNDLE_WITHOUT=test SECRET_KEY_BASE=not-used-here bin/rails assets:precompile && \
    BUNDLE_WITHOUT=test bundle exec bootsnap precompile -j 1 --gemfile app/ config/ lib/

FROM base
ENV BUNDLE_WITHOUT=test HOME=/tmp
COPY --from=build /gems /gems
COPY --from=assets /app /app
USER 1000:1000
EXPOSE 3000
CMD ["bundle", "exec", "puma", "-C", "config/puma.rb"]
