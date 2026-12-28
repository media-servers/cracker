# Stage 1: Build Flutter Web (Wasm + dart2js fallback)
FROM ghcr.io/cirruslabs/flutter:stable AS builder

WORKDIR /app

# Cache dependencies first
COPY pubspec.yaml pubspec.lock ./
RUN flutter pub get

# Copy remaining source files and compile Web Wasm release bundle
COPY . .
RUN flutter build web --release --wasm

# Stage 2: Serve static bundle with Nginx
FROM nginx:alpine AS runner

COPY --from=builder /app/build/web /usr/share/nginx/html
COPY docker/nginx.conf /etc/nginx/conf.d/default.conf

EXPOSE 80

CMD ["nginx", "-g", "daemon off;"]
