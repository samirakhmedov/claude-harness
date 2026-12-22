ARG TAG=3.14
FROM --platform=linux/amd64 python:3.14-slim AS build
RUN echo build
FROM build AS test
FROM debian:trixie-slim
