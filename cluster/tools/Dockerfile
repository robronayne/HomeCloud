# Tools for jobs in the cluster, so that none of them downloads anything when it starts.
# kubectl, ssh and jq are for the monthly patching, in ../helm/patching.
# To release a change, raise the number in VERSION, and the tag where the image is used.
ARG ALPINE_IMAGE=alpine:3.25.1
FROM ${ALPINE_IMAGE}
RUN apk add --no-cache age aws-cli bash curl jq kubectl openssh-client sqlite tar && \
    adduser -D -H -u 1000 tools  # ssh refuses to run as a user without a name
USER 1000:1000
