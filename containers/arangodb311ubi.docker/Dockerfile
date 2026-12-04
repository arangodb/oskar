FROM registry.access.redhat.com/ubi9/ubi-minimal:latest AS base
RUN microdnf update -y && rm -rf /var/cache/yum
RUN PACKAGES_REPO="https://mirror.stream.centos.org/9-stream/BaseOS/$(uname -p)/os/Packages" && \
    NUMA_PACKAGES_VERSION="2.0.19-3.el9.$(uname -p)" && \
    microdnf -y --setopt=install_weak_deps=0 install gpg wget binutils libatomic && \
    for i in numactl-libs numactl; do \
      curl -fL -O $PACKAGES_REPO/$i-$NUMA_PACKAGES_VERSION.rpm || exit 1; \
    done && \
    rpm -i numactl-libs-$NUMA_PACKAGES_VERSION.rpm numactl-$NUMA_PACKAGES_VERSION.rpm && \
    rm -f numactl-libs-$NUMA_PACKAGES_VERSION.rpm numactl-$NUMA_PACKAGES_VERSION.rpm && \
    microdnf clean all

# Flatten: no layer keeps the outdated packages of the base image
FROM scratch
COPY --from=base / /
ENV PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin container=oci
LABEL org.opencontainers.image.authors="hackers@arangodb.com"

# Metadata (required)
ARG name
ARG vendor
ARG version
ARG release
ARG summary
ARG description
ARG maintainer

LABEL name="$name" \
      vendor="$vendor" \
      version="$version" \
      release="$release" \
      summary="$summary" \
      description="$description" \
      maintainer="$maintainer"

ADD ./LICENSE /licenses/LICENSE

ENV GLIBCXX_FORCE_NEW=1

ADD install.tar.gz /
COPY setup.sh /setup.sh
RUN /setup.sh && rm /setup.sh

# Adjust TZ by default since tzdata package isn't present (BTS-913)
RUN echo "UTC" > /etc/timezone

# The following is magic for unholy OpenShift security business.
# Containers in OpenShift by default run with a random UID but with GID 0,
# and we want that they can access the database and doc directories even
# without a volume mount:
RUN chgrp 0 /var/lib/arangodb3 /var/lib/arangodb3-apps && \
    chmod 775 /var/lib/arangodb3 /var/lib/arangodb3-apps

# retain the database directory and the Foxx Application directory
VOLUME ["/var/lib/arangodb3", "/var/lib/arangodb3-apps"]

COPY entrypoint.sh /entrypoint.sh
RUN ["chmod", "+x", "/entrypoint.sh"]
ENTRYPOINT [ "/entrypoint.sh" ]

EXPOSE 8529
CMD ["arangod"]
