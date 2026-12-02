#include <stdio.h>
#include <string.h>
#include <wchar.h>
#include <windows.h>

#include <freerdp/client/channels.h>
#include <freerdp/client/cmdline.h>
#include <freerdp/freerdp.h>
#include <freerdp/svc.h>

typedef struct
{
    freerdp* instance;
    void* plugin;
    PCHANNEL_INIT_EVENT_EX_FN event;
    BOOL open;
} Channel;

static UINT VCAPITYPE mock_init(void* plugin, void* context, void* handle, PCHANNEL_DEF definition,
                               INT count, ULONG version, PCHANNEL_INIT_EVENT_EX_FN event)
{
    (void)context;
    (void)version;
    Channel* channel = handle;
    if (count != 1 || strcmp(definition->name, "rdpdr") != 0)
        return CHANNEL_RC_BAD_CHANNEL;
    channel->plugin = plugin;
    channel->event = event;
    return CHANNEL_RC_OK;
}

static UINT VCAPITYPE mock_open(void* handle, DWORD* opened, char* name, PCHANNEL_OPEN_EVENT_EX_FN event)
{
    (void)event;
    Channel* channel = handle;
    if (channel->open || strcmp(name, "rdpdr") != 0)
        return CHANNEL_RC_BAD_CHANNEL;
    *opened = 1;
    channel->open = TRUE;
    return CHANNEL_RC_OK;
}

static UINT VCAPITYPE mock_close(void* handle, DWORD opened)
{
    Channel* channel = handle;
    if (opened != 1 || !channel->open)
        return CHANNEL_RC_BAD_CHANNEL;
    channel->open = FALSE;
    return CHANNEL_RC_OK;
}

static UINT VCAPITYPE mock_write(void* handle, DWORD opened, void* data, ULONG length, void* user)
{
    (void)handle;
    (void)opened;
    (void)data;
    (void)length;
    (void)user;
    return CHANNEL_RC_NOT_CONNECTED;
}

static BOOL CALLBACK count_windows(HWND window, LPARAM parameter)
{
    DWORD process = 0;
    WCHAR name[64] = { 0 };
    GetWindowThreadProcessId(window, &process);
    if (process == GetCurrentProcessId() && GetClassNameW(window, name, 64) &&
        wcscmp(name, L"DRIVE_HOTPLUG") == 0)
    {
        unsigned int* count = (unsigned int*)parameter;
        ++*count;
    }
    return TRUE;
}

static BOOL wait_for_windows(unsigned int expected)
{
    for (unsigned int attempt = 0; attempt < 200; ++attempt)
    {
        unsigned int count = 0;
        EnumWindows(count_windows, (LPARAM)&count);
        if (count == expected)
            return TRUE;
        Sleep(25);
    }
    fprintf(stderr, "Timed out waiting for %u drive notification windows\n", expected);
    return FALSE;
}

static BOOL initialize(Channel* channel, PVIRTUALCHANNELENTRYEX entry)
{
    channel->instance = freerdp_new();
    if (!channel->instance || !freerdp_context_new(channel->instance))
        return FALSE;

    char* args[] = { "lifecycle", "/v:127.0.0.1", "/drive:hotplug,DynamicDrives" };
    rdpContext* context = channel->instance->context;
    if (freerdp_client_settings_parse_command_line(context->settings, 3, args, FALSE) < 0)
        return FALSE;

    CHANNEL_ENTRY_POINTS_FREERDP_EX points = { 0 };
    points.cbSize = sizeof(points);
    points.protocolVersion = VIRTUAL_CHANNEL_VERSION_WIN2000;
    points.MagicNumber = FREERDP_CHANNEL_MAGIC_NUMBER;
    points.context = context;
    points.pVirtualChannelInitEx = mock_init;
    points.pVirtualChannelOpenEx = mock_open;
    points.pVirtualChannelCloseEx = mock_close;
    points.pVirtualChannelWriteEx = mock_write;
    if (!entry((PCHANNEL_ENTRY_POINTS_EX)&points, channel) || !channel->event)
        return FALSE;
    channel->event(channel->plugin, channel, CHANNEL_EVENT_INITIALIZED, NULL, 0);
    return getChannelError(context) == CHANNEL_RC_OK;
}

static BOOL signal_event(Channel* channel, UINT event, BOOL open)
{
    channel->event(channel->plugin, channel, event, NULL, 0);
    return channel->open == open && getChannelError(channel->instance->context) == CHANNEL_RC_OK;
}

static void cleanup(Channel* channel)
{
    if (channel->event)
    {
        if (channel->open)
            (void)signal_event(channel, CHANNEL_EVENT_DISCONNECTED, FALSE);
        channel->event(channel->plugin, channel, CHANNEL_EVENT_TERMINATED, NULL, 0);
    }
    if (channel->instance)
    {
        freerdp_context_free(channel->instance);
        freerdp_free(channel->instance);
    }
}

int main(void)
{
    PVIRTUALCHANNELENTRY base = freerdp_channels_load_static_addin_entry(
        "rdpdr", NULL, NULL, FREERDP_ADDIN_CHANNEL_STATIC | FREERDP_ADDIN_CHANNEL_ENTRYEX);
    PVIRTUALCHANNELENTRYEX entry = WINPR_FUNC_PTR_CAST(base, PVIRTUALCHANNELENTRYEX);
    Channel first = { 0 };
    Channel second = { 0 };
    BOOL ok = entry && initialize(&first, entry) && initialize(&second, entry) &&
              signal_event(&first, CHANNEL_EVENT_CONNECTED, TRUE) && wait_for_windows(1) &&
              signal_event(&second, CHANNEL_EVENT_CONNECTED, TRUE) && wait_for_windows(2) &&
              signal_event(&first, CHANNEL_EVENT_DISCONNECTED, FALSE) && wait_for_windows(1) &&
              signal_event(&first, CHANNEL_EVENT_CONNECTED, TRUE) && wait_for_windows(2) &&
              signal_event(&second, CHANNEL_EVENT_DISCONNECTED, FALSE) && wait_for_windows(1) &&
              signal_event(&first, CHANNEL_EVENT_DISCONNECTED, FALSE) && wait_for_windows(0) &&
              signal_event(&first, CHANNEL_EVENT_CONNECTED, TRUE) && wait_for_windows(1) &&
              signal_event(&first, CHANNEL_EVENT_DISCONNECTED, FALSE) && wait_for_windows(0);
    cleanup(&second);
    cleanup(&first);
    if (ok)
        puts("rdpdr.lifecycle=passed");
    return ok ? 0 : 1;
}
