# Lab 22: the "agent" image, built twice (v1 and v2) from the training tools
# image. In-place image updates on Docker need two things the tools image does
# not have: a numeric USER that matches the sandbox's recorded identity, and
# /sandbox as the working directory.
ARG BASE=openshell-training/tools:0.1.12
FROM ${BASE}
ARG AGENT_VERSION=v1
USER root
RUN mkdir -p /usr/share/lab22 && echo "${AGENT_VERSION}" > /usr/share/lab22/VERSION
USER 1000:1000
WORKDIR /sandbox
