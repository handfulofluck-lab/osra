# Two images from one file. Without a target: the full one, for staging and docker compose.
# `--target production`: Python, its packages and this folder on a base without a shell, Perl or system tools
# (.github/workflows/ai-engine-publish.yml). It runs as a user without rights.
FROM python:3.11-slim@sha256:460ebf263e489b10d56154d7e3f4380623a3dbbb28c1c71d49a0a9766864801d AS full
WORKDIR /app
COPY requirements.txt .
# Install CPU-only PyTorch first so linux/amd64 Fargate images stay lean without CUDA wheels.
RUN pip install --no-cache-dir --index-url https://download.pytorch.org/whl/cpu torch==2.3.0 \
 && pip install --no-cache-dir -r requirements.txt
COPY . .
EXPOSE 8000
CMD ["uvicorn", "app:app", "--host", "0.0.0.0", "--port", "8000"]

# Everything Python needs, and nothing it doesn't: no pip, no SQLite, no terminal or old database modules. The four
# system libraries are the ones the base below doesn't have; `ldd` names them, and a missing one stops the build.
FROM full AS parts
RUN set -eu; python=/usr/local/lib/python3.11; \
    rm -rf "$python"/site-packages/pip* "$python"/ensurepip "$python"/idlelib "$python"/test "$python"/tkinter "$python"/sqlite3 \
      "$python"/lib-dynload/_sqlite3.* "$python"/lib-dynload/_curses* "$python"/lib-dynload/readline.* \
      "$python"/lib-dynload/_dbm.* "$python"/lib-dynload/_gdbm.* "$python"/lib-dynload/_crypt.* "$python"/lib-dynload/_tkinter.* \
      /usr/local/bin/pip* /usr/local/bin/idle*; \
    mkdir /libs; \
    for lib in libbz2.so.1.0 libffi.so.8 liblzma.so.5 libuuid.so.1; do cp -L "/lib/x86_64-linux-gnu/$lib" /libs/; done

FROM gcr.io/distroless/cc-debian13:nonroot@sha256:147226966a55b5d45e282d5c504872f2b0abcc2ef2a3a7eba44f8e175f872bdd AS production
COPY --from=parts /libs/ /usr/lib/x86_64-linux-gnu/
COPY --from=parts /usr/local/ /usr/local/
COPY --from=parts /app/ /app/
ENV LD_LIBRARY_PATH=/usr/local/lib PYTHONUNBUFFERED=1
WORKDIR /app
# Fails the build when a module can't find its library, or when a shell is back.
RUN ["python", "-c", "import bz2, ctypes, lzma, ssl, uuid, zlib, torch, transformers, boto3, app, production_scoring; import os; assert os.getuid() != 0 and not os.path.exists('/bin/sh')"]
EXPOSE 8000
CMD ["python", "-m", "uvicorn", "app:app", "--host", "0.0.0.0", "--port", "8000"]

FROM full
