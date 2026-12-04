#include <dlfcn.h>
#include <math.h>
#include <stddef.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>

#import <SDL3/SDL.h>
#import <AppKit/AppKit.h>

typedef struct SDL_Window SDL_Window;
typedef uint64_t SDL_WindowFlags;

extern SDL_Window *SDL_CreateWindow(const char *, int, int, SDL_WindowFlags);
extern SDL_Window *SDL_CreateWindowWithProperties(SDL_PropertiesID);
extern bool SDL_SetWindowFullscreen(SDL_Window *, bool);

__attribute__((visibility("default"))) void rds_apply_session_dock_icon(void) {
    const char *icon_path = getenv("RDS_SESSION_ICON_PATH");
    const char *session_title = getenv("RDS_SESSION_TITLE");
    NSString *title = session_title != NULL && session_title[0] != '\0'
        ? [NSString stringWithUTF8String:session_title]
        : nil;
    NSImage *image = nil;
    if (icon_path != NULL && icon_path[0] != '\0') {
        NSString *path = [NSString stringWithUTF8String:icon_path];
        if (path != nil) {
            image = [[NSImage alloc] initWithContentsOfFile:path];
        }
    }

    if (title != nil) {
        setprogname(title.UTF8String);
        NSProcessInfo.processInfo.processName = title;
    }
    if (image == nil) {
        return;
    }

    NSApplication *application = [NSApplication sharedApplication];
    [application setActivationPolicy:NSApplicationActivationPolicyRegular];
    application.applicationIconImage = image;

    NSImageView *dockImageView = [[NSImageView alloc] initWithFrame:NSMakeRect(0, 0, 128, 128)];
    dockImageView.image = image;
    dockImageView.imageScaling = NSImageScaleProportionallyUpOrDown;
    application.dockTile.contentView = dockImageView;
    [application.dockTile display];
}

