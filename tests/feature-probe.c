#include <stdio.h>
#include <string.h>

#include <windows.h>
#include <mfapi.h>
#include <mfidl.h>
#include <mftransform.h>

#include <winpr/ssl.h>
#include <freerdp/client/channels.h>
#include <freerdp/codec/h264.h>

#include <libavcodec/avcodec.h>
#include <libavutil/hwcontext.h>
#include <libswresample/swresample.h>
#include <wels/codec_api.h>

#ifdef DISTRIBUTION_EXPERIMENTAL
#include <CL/cl.h>
#endif

static int check_decoder(enum AVCodecID id, const char* name)
{
    const AVCodec* decoder = avcodec_find_decoder(id);
    AVCodecContext* context = decoder ? avcodec_alloc_context3(decoder) : NULL;
    const int available = context && avcodec_open2(context, decoder, NULL) == 0;
    printf("decoder.%s=%d\n", name, available);
    avcodec_free_context(&context);
    return available;
}

static int check_openh264(void)
{
    ISVCDecoder* decoder = NULL;
    SDecodingParam settings = { 0 };
    settings.sVideoProperty.size = sizeof(settings.sVideoProperty);
    settings.sVideoProperty.eVideoBsType = VIDEO_BITSTREAM_AVC;

    if (WelsCreateDecoder(&decoder) != 0 || !decoder)
        return 0;

    const int available = ((*decoder)->Initialize(decoder, &settings) == 0);
    if (available)
        (*decoder)->Uninitialize(decoder);
    WelsDestroyDecoder(decoder);
    return available;
}

static unsigned int media_foundation_decoders(void)
{
    unsigned int count = 0;
    IMFActivate** entries = NULL;
    const MFT_REGISTER_TYPE_INFO input = { MFMediaType_Video, MFVideoFormat_H264 };
    if (FAILED(MFStartup(MF_VERSION, MFSTARTUP_NOSOCKET)))
        return 0;

    if (SUCCEEDED(MFTEnumEx(MFT_CATEGORY_VIDEO_DECODER, MFT_ENUM_FLAG_ALL, &input, NULL,
                            &entries, &count)))
    {
        for (unsigned int i = 0; i < count; ++i)
            entries[i]->lpVtbl->Release(entries[i]);
        CoTaskMemFree(entries);
    }
    MFShutdown();
    return count;
}

static int check_addin(const char* channel, const char* subsystem)
{
    const int found = freerdp_channels_load_static_addin_entry(channel, subsystem, NULL, 0) != NULL;
    printf("channel.%s%s%s=%d\n", channel, subsystem ? "." : "", subsystem ? subsystem : "", found);
    return found;
}

int main(void)
{
    const char* configuration = avcodec_configuration();
    const char* license = avcodec_license();
    const int soxr = strstr(swresample_configuration(), "--enable-libsoxr") != NULL;
    const int opus_encoder = avcodec_find_encoder_by_name("libopus") != NULL;
    const int mp3_encoder = avcodec_find_encoder_by_name("libmp3lame") != NULL;
    const int ssl = winpr_InitializeSSL(WINPR_SSL_INIT_DEFAULT);
    printf("swresample.soxr=%d\nencoder.opus=%d\nencoder.mp3=%d\nwinpr.ssl=%d\n",
           soxr, opus_encoder, mp3_encoder, ssl);
    const int redistribution = strstr(license, "LGPL") && !strstr(configuration, "--enable-gpl") &&
                               !strstr(configuration, "--enable-nonfree");
    printf("ffmpeg.license=%s\nffmpeg.configuration=%s\n", license, configuration);
    printf("swresample.configuration=%s\n", swresample_configuration());

    const int h264 = check_decoder(AV_CODEC_ID_H264, "h264");
    const int aac = check_decoder(AV_CODEC_ID_AAC, "aac");
    const int opus = check_decoder(AV_CODEC_ID_OPUS, "opus");
    const int mp3 = check_decoder(AV_CODEC_ID_MP3, "mp3");
    const int gsm = check_decoder(AV_CODEC_ID_GSM_MS, "gsm_ms");
    const int openh264 = check_openh264();
    printf("openh264.decoder=%d\nmedia_foundation.decoder_count=%u\n",
           openh264, media_foundation_decoders());

    const char* channels[] = { "drdynvc", "rdpgfx", "disp", "cliprdr", "rdpdr", "drive",
                               "urbdrc", "smartcard", "printer", "rail", "rdpei",
                               "rdpsnd", "audin" };
    int addins = 1;
    for (size_t i = 0; i < sizeof(channels) / sizeof(channels[0]); ++i)
        addins &= check_addin(channels[i], NULL);
#ifdef DISTRIBUTION_RDPECAM_MOVIE
    addins &= check_addin("rdpecam", NULL);
    addins &= check_addin("rdpecam", "movie");
#endif
    addins &= check_addin("rdpsnd", "winmm");
    addins &= check_addin("audin", "winmm");
#ifdef DISTRIBUTION_SDL_AUDIO
    addins &= check_addin("rdpsnd", "sdl");
    addins &= check_addin("audin", "sdl");
#endif

    int experimental = 1;
#ifdef DISTRIBUTION_EXPERIMENTAL
    experimental &= check_decoder(AV_CODEC_ID_HEVC, "hevc");
    int d3d11 = 0;
    int dxva2 = 0;
    enum AVHWDeviceType type = AV_HWDEVICE_TYPE_NONE;
    while ((type = av_hwdevice_iterate_types(type)) != AV_HWDEVICE_TYPE_NONE)
    {
        const char* name = av_hwdevice_get_type_name(type);
        printf("ffmpeg.device.%s=1\n", name);
        d3d11 |= type == AV_HWDEVICE_TYPE_D3D11VA;
        dxva2 |= type == AV_HWDEVICE_TYPE_DXVA2;
    }
    cl_uint platforms = 0;
    const cl_int opencl = clGetPlatformIDs(0, NULL, &platforms);
    printf("opencl.result=%d\nopencl.platform_count=%u\n", opencl, platforms);
    experimental &= d3d11 && dxva2;
#endif
    return redistribution && h264 && aac && opus && mp3 && gsm && openh264 &&
           soxr && opus_encoder && mp3_encoder && ssl && addins && experimental ? 0 : 1;
}
