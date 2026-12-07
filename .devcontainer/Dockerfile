# Make sure RUBY_VERSION matches the Ruby version in .ruby-version.
# The devcontainer image lags upstream Ruby by a patch or two — pin the
# newest tag published in BOTH this registry and docker.io/library/ruby.
ARG RUBY_VERSION=4.0.10
FROM ghcr.io/rails/devcontainer/images/ruby:$RUBY_VERSION

# Ensure binding is always 0.0.0.0
# Binds the server to all IP addresses of the container, so it can be accessed from outside the container.
ENV BINDING="0.0.0.0"
