# Tools for jobs in the cluster, so that none of them downloads anything when it starts.
# To release a change, raise the number in VERSION, and the tag where the image is used.
ARG ALPINE_IMAGE=alpine:3.25.1
FROM ${ALPINE_IMAGE}
RUN apk add --no-cache age aws-cli sqlite tar
USER 1000:1000
