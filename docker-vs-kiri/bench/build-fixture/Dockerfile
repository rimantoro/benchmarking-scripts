FROM alpine:3.22
RUN apk add --no-cache build-base
WORKDIR /src
COPY app.c .
RUN gcc -O2 -o /usr/local/bin/app app.c
CMD ["app"]
