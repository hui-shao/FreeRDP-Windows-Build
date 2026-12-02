# The Windows camera backend, SDL audio and WebView helper arrived later.
set(CHANNEL_RDPECAM_CLIENT OFF CACHE BOOL "3.31.1 requires Video4Linux or Android" FORCE)
unset(WITH_RDPECAM_MOVIE CACHE)
unset(WITH_RDPECAM_GSTREAMER CACHE)
unset(WITH_SDL_AUDIO CACHE)
unset(WITH_WEBVIEW_AAD_AUTH_HELPER CACHE)

# This tag's Media Foundation codec has a build error and an encoder stub.
# The historical configuration still requires FFmpeg and OpenH264.
set(WITH_MEDIA_FOUNDATION OFF CACHE BOOL "3.31.1 Media Foundation backend is incomplete" FORCE)
