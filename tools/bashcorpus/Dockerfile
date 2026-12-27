# Capture image for the BashCore differential-test corpus.
#
# Same base as the corpus specification (ubuntu:24.04 -> GNU bash 5.2.21(1)-release)
# plus python3, which the plain ubuntu:24.04 image does not ship.
#
#   docker build -t bashcorpus-ubuntu:24.04 tools/bashcorpus
#   docker run --rm -v "<repo>:/repo" bashcorpus-ubuntu:24.04 \
#       python3 /repo/tools/bashcorpus/capture.py
#
# Never use -it: capture.py is a batch tool.
FROM ubuntu:24.04

RUN apt-get update \
 && DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends python3 \
 && rm -rf /var/lib/apt/lists/*
