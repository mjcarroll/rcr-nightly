# BuildBuddy executor image: the stock RBE image plus the libraries the "Qt runtime libraries" step of
# nightly.yml installs on the runner (PySide6 dlopens libEGL, the rviz tests link libOpenGL).
FROM gcr.io/flame-public/rbe-ubuntu24-04:latest
LABEL org.opencontainers.image.source=https://github.com/mjcarroll/rcr-nightly
USER root
RUN apt-get update -qq && DEBIAN_FRONTEND=noninteractive apt-get install -y -qq --no-install-recommends \
      libegl1 libgl1 libopengl0 libglx0 libx11-6 libxcb1 libxkbcommon0 libfontconfig1 libdbus-1-3 \
      xvfb libgl1-mesa-dri \
    && rm -rf /var/lib/apt/lists/*
COPY --chmod=755 with-display /usr/local/bin/with-display
