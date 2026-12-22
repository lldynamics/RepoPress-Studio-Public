FROM node:24.23.0-bookworm@sha256:9a870218441ce75f25e49dff2ab2a8eefd47004b77da810b4b51986adf4cffcc

# git is required for local Git publishing; ca-certificates for HTTPS AI/RSS/web fetch.
# poppler-utils (pdftotext/pdftoppm) enables PDF text extraction and scanned-PDF OCR.
# ffmpeg enables HEIC/WebP conversion, resizing, cropping, thumbnails, JPEG optimization, and podcast audio transcoding.
RUN apt-get update \
    && apt-get install -y --no-install-recommends git ca-certificates poppler-utils python3 tesseract-ocr tesseract-ocr-chi-sim tesseract-ocr-eng ffmpeg \
    && rm -rf /var/lib/apt/lists/*

WORKDIR /app

COPY LICENSE TRADEMARKS.md ./
COPY Sources/RepoPressWorkbenchServer ./Sources/RepoPressWorkbenchServer
COPY Sources/PersonalSitePublisherMac/Resources/AppIcon.icns \
     Sources/PersonalSitePublisherMac/Resources/workbench.html \
     Sources/PersonalSitePublisherMac/Resources/workbench*.css \
     Sources/PersonalSitePublisherMac/Resources/workbench-en.json \
     Sources/PersonalSitePublisherMac/Resources/workbench*.js \
     ./Sources/PersonalSitePublisherMac/Resources/
COPY Sources/PersonalSitePublisherMac/Resources/BlockPreview/katex.min.js \
     Sources/PersonalSitePublisherMac/Resources/BlockPreview/katex-LICENSE.txt \
     Sources/PersonalSitePublisherMac/Resources/BlockPreview/mermaid.min.js \
     Sources/PersonalSitePublisherMac/Resources/BlockPreview/mermaid-LICENSE.txt \
     ./Sources/PersonalSitePublisherMac/Resources/BlockPreview/

# Keep /app owned by root:root (read-only to the unprivileged node runtime user).
RUN mkdir -p /data /sites /config \
    && chown -R node:node /data /sites /config

USER node
ENV NODE_ENV=production

EXPOSE 18461

HEALTHCHECK --interval=30s --timeout=5s --start-period=10s --retries=3 \
  CMD ["node", "/app/Sources/RepoPressWorkbenchServer/main.mjs", "status", "--config", "/config/workbench.json"]

ENTRYPOINT ["node", "/app/Sources/RepoPressWorkbenchServer/main.mjs"]
CMD ["serve", "--config", "/config/workbench.json", "--host", "0.0.0.0", "--no-initial-pair"]
