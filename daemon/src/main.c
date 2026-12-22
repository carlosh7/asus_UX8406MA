/*
 * Zenbook Duo Linux - Hardware Daemon
 * Monitors keyboard USB connection and auto-toggles displays
 * Optimized: direct sysfs reads, no popen/system calls
 */

#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
#include <stdbool.h>
#include <signal.h>
#include <sys/types.h>
#include <sys/stat.h>
#include <sys/wait.h>
#include <dirent.h>
#include <time.h>
#include <errno.h>
#include <stdarg.h>

#define CONF_PATH_DEFAULT "/etc/zenbook-duo/zenbook-duo.conf"
#define KB_VENDOR "0b05"
#define KB_PRODUCT "1b2c"
#define USB_DEVICES_PATH_DEFAULT "/sys/bus/usb/devices"
#define BACKLIGHT_DIR_DEFAULT "/sys/class/backlight"

/* Rutas sustituibles por entorno (ZB_*) para el banco de pruebas
   (scripts/test-daemon.sh); sin esas variables son las de siempre. */
static const char *conf_path(void) {
    const char *v = getenv("ZB_DAEMON_CONF");
    return (v && *v) ? v : CONF_PATH_DEFAULT;
}
static const char *usb_devices_path(void) {
    const char *v = getenv("ZB_USB_DEVICES");
    return (v && *v) ? v : USB_DEVICES_PATH_DEFAULT;
}
static const char *backlight_dir(void) {
    const char *v = getenv("ZB_BACKLIGHT_DIR");
    return (v && *v) ? v : BACKLIGHT_DIR_DEFAULT;
}

typedef struct {
    int auto_display;
    int auto_brightness;
    int auto_bluetooth;
    int battery_limit;
    char brightness_main[256];
    char brightness_bottom[256];
    int poll_interval;
} Config;

static volatile int running = 1;

void signal_handler(int sig) {
    (void)sig;
    running = 0;
}

/* exec_cmd() lanza hijos con waitpid(WNOHANG) y sigue: sin este handler los
   hijos terminados quedan como zombies del servicio (2 confirmados en host) */
void sigchld_handler(int sig) {
    (void)sig;
    int saved = errno;
    while (waitpid(-1, NULL, WNOHANG) > 0) {}
    errno = saved;
}

/* Log to stderr (captured by systemd journal) */
void log_msg(const char *fmt, ...) {
    va_list args;
    va_start(args, fmt);
    time_t now = time(NULL);
    char timebuf[64];
    strftime(timebuf, sizeof(timebuf), "%Y-%m-%d %H:%M:%S", localtime(&now));
    fprintf(stderr, "[%s] ", timebuf);
    vfprintf(stderr, fmt, args);
    fprintf(stderr, "\n");
    va_end(args);
}

/* Check if keyboard is attached via USB by reading sysfs.
   Devuelve 1 = conectado, 0 = no está, -1 = no se pudo mirar (ronda 12, B9). */
int keyboard_attached_usb(void) {
    const char *usb_path = usb_devices_path();
    DIR *dir = opendir(usb_path);
    if (!dir) {
        /* Un fallo de lectura no es "teclado quitado": se avisa (la 1.ª vez y
           luego cada ~5 min con poll de 2 s) y el llamador deja el estado como esté */
        static int fails = 0;
        fails++;
        if (fails == 1 || fails % 150 == 0)
            log_msg("WARNING: no se puede leer %s (%s), intento %d", usb_path, strerror(errno), fails);
        return -1;
    }
    
    struct dirent *entry;
    int found = 0;
    
    while ((entry = readdir(dir)) != NULL) {
        /* Skip . and .. and interfaces (contain ':') */
        if (entry->d_name[0] == '.' || strchr(entry->d_name, ':') != NULL)
            continue;
        
        /* Check if this is a USB device directory */
        char vendor_path[512];
        char product_path[512];
        snprintf(vendor_path, sizeof(vendor_path), "%s/%s/idVendor", usb_path, entry->d_name);
        snprintf(product_path, sizeof(product_path), "%s/%s/idProduct", usb_path, entry->d_name);
        
        FILE *fv = fopen(vendor_path, "r");
        if (!fv) continue;
        
        char vendor[16] = {0};
        if (!fgets(vendor, sizeof(vendor), fv)) { fclose(fv); continue; }
        fclose(fv);
        
        /* Remove newline */
        vendor[strcspn(vendor, "\n")] = 0;
        
        if (strcmp(vendor, KB_VENDOR) != 0) continue;
        
        FILE *fp = fopen(product_path, "r");
        if (!fp) continue;
        
        char product[16] = {0};
        if (!fgets(product, sizeof(product), fp)) { fclose(fp); continue; }
        fclose(fp);
        
        product[strcspn(product, "\n")] = 0;
        
        if (strcmp(product, KB_PRODUCT) == 0) {
            found = 1;
            break;
        }
    }
    
    closedir(dir);
    return found;
}

/* Write value to sysfs file. En sysfs la escritura va bufferizada: un error del
   controlador (dispositivo que desaparece, valor rechazado) suele salir en el
   cierre, no en fprintf — por eso también se revisa fclose (ronda 12, B9). */
int sysfs_write(const char *path, const char *value) {
    FILE *fp = fopen(path, "w");
    if (!fp) return -1;
    int ret = fprintf(fp, "%s", value);
    if (fflush(fp) != 0) ret = -1;
    if (fclose(fp) != 0) ret = -1;
    return (ret > 0) ? 0 : -1;
}

/* Read value from sysfs file */
int sysfs_read(const char *path, char *buf, size_t len) {
    FILE *fp = fopen(path, "r");
    if (!fp) return -1;
    if (fgets(buf, len, fp) == NULL) {
        fclose(fp);
        return -1;
    }
    fclose(fp);
    buf[strcspn(buf, "\n")] = 0;
    return 0;
}

/* Execute command (for display management - uses exec) */
void exec_cmd(const char *cmd, const char *arg1) {
    pid_t pid = fork();
    if (pid < 0) {
        log_msg("ERROR: fork() fallo al lanzar %s: %s", cmd, strerror(errno));
        return;
    }
    if (pid == 0) {
        /* Child process - session detected via loginctl by duo */
        if (arg1) {
            execlp(cmd, cmd, arg1, (char *)NULL);
        } else {
            execlp(cmd, cmd, (char *)NULL);
        }
        /* Ronda 12 (B9): antes moría mudo con código 127 y nadie sabía por qué
           la pantalla no cambiaba */
        int err = errno;
        log_msg("ERROR: no se pudo lanzar %s: %s", cmd, strerror(err));
        _exit(127);
    }
    /* Parent: wait briefly, then continue */
    int status;
    waitpid(pid, &status, WNOHANG);
}

void set_display_both() {
    exec_cmd("duo", "both");
    usleep(500000);  // Wait 500ms for display to switch
    exec_cmd("touch-remap.sh", NULL);  // Re-map touch to active displays (Wayland)
}

void set_display_top() {
    exec_cmd("duo", "top");
    usleep(500000);  // Wait 500ms for display to switch
    exec_cmd("touch-remap.sh", NULL);  // Re-map touch to active displays (Wayland)
}

void sync_brightness(const Config *cfg) {
    char main_val[32] = {0};
    if (sysfs_read(cfg->brightness_main, main_val, sizeof(main_val)) == 0) {
        sysfs_write(cfg->brightness_bottom, main_val);
    }
}

/* toggle_bluetooth() eliminada (ronda 6): era código muerto y con bug latente
   — `rfkill block` sin tipo falla, y con bloqueo global habría apagado el WiFi.
   El toggle de bluetooth lo hace scripts/toggle-bluetooth.sh vía hotkey F10. */

/* Detecta la retroiluminación de la pantalla principal dentro de bdir: primero
   el panel eDP-1 con el nombre nuevo del kernel, luego intel_backlight y, solo
   si ninguno existe, otra "raw" que no sea la de abajo. Nunca asus_screenpad:
   también es "raw" pero no es una pantalla (es la luz extra del teclado) y el
   respaldo anterior podía elegirla. Devuelve 1 si encontró una.
   (Ronda 12, mejora 6.) */
int detect_main_backlight(const char *bdir, const char *bottom_path, char *out, size_t out_len) {
    static const char *preferred[] = { "-eDP-1-backlight", "intel_backlight" };
    char cand[512];
    size_t i;
    for (i = 0; i < sizeof(preferred) / sizeof(preferred[0]); i++) {
        DIR *d = opendir(bdir);
        if (!d) return 0;
        struct dirent *e;
        while ((e = readdir(d)) != NULL) {
            if (e->d_name[0] == '.') continue;
            if (strstr(e->d_name, preferred[i]) == NULL) continue;
            snprintf(cand, sizeof(cand), "%s/%s/brightness", bdir, e->d_name);
            if (access(cand, F_OK) != 0) continue;
            snprintf(out, out_len, "%s", cand);
            closedir(d);
            return 1;
        }
        closedir(d);
    }

    /* Rescate: otra retroiluminación "raw" que no sea la de abajo */
    DIR *d = opendir(bdir);
    if (!d) return 0;
    struct dirent *e;
    int found = 0;
    while ((e = readdir(d)) != NULL) {
        if (e->d_name[0] == '.') continue;
        if (strstr(e->d_name, "screenpad") != NULL) continue;
        if (strstr(e->d_name, "-eDP-2-backlight") != NULL) continue;
        char typebuf[512];
        snprintf(typebuf, sizeof(typebuf), "%s/%s/type", bdir, e->d_name);
        FILE *ft = fopen(typebuf, "r");
        if (!ft) continue;
        char t[32] = {0};
        if (!fgets(t, sizeof(t), ft)) { fclose(ft); continue; }
        fclose(ft);
        if (strncmp(t, "raw", 3) != 0) continue;
        snprintf(cand, sizeof(cand), "%s/%s/brightness", bdir, e->d_name);
        if (strcmp(cand, bottom_path) == 0 || access(cand, F_OK) != 0) continue;
        snprintf(out, out_len, "%s", cand);
        found = 1;
        break;
    }
    closedir(d);
    return found;
}

/* Copia una ruta a un campo de la config solo si cabe entera */
static void set_path(char *dst, size_t dst_len, const char *src) {
    if (strlen(src) < dst_len) snprintf(dst, dst_len, "%s", src);
}

void load_config(Config *cfg) {
    memset(cfg, 0, sizeof(Config));
    cfg->auto_display = 1;
    cfg->auto_brightness = 1;
    cfg->auto_bluetooth = 1;
    cfg->battery_limit = 80;
    cfg->poll_interval = 2;
    const char *bpath = backlight_dir();
    snprintf(cfg->brightness_main, sizeof(cfg->brightness_main), "%s/intel_backlight/brightness", bpath);
    snprintf(cfg->brightness_bottom, sizeof(cfg->brightness_bottom), "%s/card1-eDP-2-backlight/brightness", bpath);

    /* Detect the DRM card exposing eDP panels (card0 on older Ubuntu, card1+ newer) */
    char detected_bottom[512] = {0};
    DIR *bdir = opendir(bpath);
    if (bdir) {
        struct dirent *be;
        while ((be = readdir(bdir)) != NULL) {
            if (be->d_name[0] == '.') continue;
            if (strstr(be->d_name, "-eDP-2-backlight") != NULL) {
                snprintf(detected_bottom, sizeof(detected_bottom),
                         "%s/%s/brightness", bpath, be->d_name);
                set_path(cfg->brightness_bottom, sizeof(cfg->brightness_bottom), detected_bottom);
                break;
            }
        }
        closedir(bdir);
    }

    /* Fallback del principal: si el path por defecto no existe, usar la detectada
       (p.ej. renombres de kernel) */
    char detected_main[512] = {0};
    detect_main_backlight(bpath, cfg->brightness_bottom, detected_main, sizeof(detected_main));
    if (access(cfg->brightness_main, F_OK) != 0 && detected_main[0] != '\0') {
        set_path(cfg->brightness_main, sizeof(cfg->brightness_main), detected_main);
    }

    FILE *fp = fopen(conf_path(), "r");
    if (!fp) {
        log_msg("Config file not found, using defaults");
        log_msg("Backlights: main=%s, bottom=%s", cfg->brightness_main, cfg->brightness_bottom);
        return;
    }
    
    char line[256];
    while (fgets(line, sizeof(line), fp)) {
        if (line[0] == '#' || line[0] == '\n') continue;
        char key[64], val[128];
        if (sscanf(line, "%63[^=]=%127s", key, val) == 2) {
            if (strcmp(key, "auto_display") == 0) cfg->auto_display = atoi(val);
            else if (strcmp(key, "auto_brightness") == 0) cfg->auto_brightness = atoi(val);
            else if (strcmp(key, "auto_bluetooth") == 0) cfg->auto_bluetooth = atoi(val);
            else if (strcmp(key, "battery_limit") == 0) cfg->battery_limit = atoi(val);
            else if (strcmp(key, "brightness_main") == 0) strncpy(cfg->brightness_main, val, sizeof(cfg->brightness_main)-1);
            else if (strcmp(key, "brightness_bottom") == 0) strncpy(cfg->brightness_bottom, val, sizeof(cfg->brightness_bottom)-1);
            else if (strcmp(key, "poll_interval") == 0) cfg->poll_interval = atoi(val);
        }
    }
    fclose(fp);

    /* If the configured bottom-backlight path doesn't exist, fall back to the detected one */
    if (access(cfg->brightness_bottom, F_OK) != 0 && detected_bottom[0] != '\0') {
        set_path(cfg->brightness_bottom, sizeof(cfg->brightness_bottom), detected_bottom);
    }
    /* Lo mismo para la principal (ronda 12, mejora 6): la config guarda la ruta
       del día en que se escribió; si el kernel renombró la pantalla, usar la detectada */
    if (access(cfg->brightness_main, F_OK) != 0 && detected_main[0] != '\0') {
        log_msg("brightness_main de la config no existe (%s); usando %s",
                cfg->brightness_main, detected_main);
        set_path(cfg->brightness_main, sizeof(cfg->brightness_main), detected_main);
    }
    
    log_msg("Config loaded: auto_display=%d, auto_brightness=%d, poll=%ds, main=%s, bottom=%s",
            cfg->auto_display, cfg->auto_brightness, cfg->poll_interval,
            cfg->brightness_main, cfg->brightness_bottom);
}

void print_usage(const char *prog) {
    printf("Usage: %s <command>\n", prog);
    printf("Commands:\n");
    printf("  daemon        - Run as daemon (background monitor)\n");
    printf("  status        - Show current keyboard/display status\n");
    printf("  display-both  - Enable both displays\n");
    printf("  display-top   - Enable only top display\n");
    printf("  brightness    - Sync brightness\n");
    printf("  battery N     - Set battery limit to N%%\n");
    printf("  help          - Show this help\n");
}

int main(int argc, char *argv[]) {
    if (argc < 2) {
        print_usage(argv[0]);
        return 1;
    }
    
    Config cfg;
    load_config(&cfg);
    
    if (strcmp(argv[1], "daemon") == 0) {
        signal(SIGINT, signal_handler);
        signal(SIGTERM, signal_handler);
        signal(SIGCHLD, sigchld_handler);
        
        log_msg("Zenbook Duo Daemon started");
        log_msg("Settings: auto_display=%d, auto_brightness=%d, auto_bluetooth=%d",
                cfg.auto_display, cfg.auto_brightness, cfg.auto_bluetooth);
        
        int last_kb_state = -1;
        
        while (running) {
            int kb_usb = keyboard_attached_usb();
            /* Ronda 12 (B9): "no se pudo mirar" (-1) contaba como "teclado
               quitado" y el demonio cambiaba de pantalla sin motivo */
            if (kb_usb < 0) {
                sleep(cfg.poll_interval);
                continue;
            }
            int kb_attached = (kb_usb > 0);
            
            if (last_kb_state != kb_attached) {
                last_kb_state = kb_attached;
                
                if (kb_attached) {
                    log_msg("Keyboard attached - switching to top display");
                    set_display_top();
                } else {
                    log_msg("Keyboard detached - switching to both displays");
                    set_display_both();
                }
                
                if (cfg.auto_brightness) {
                    sync_brightness(&cfg);
                }
            }
            
            sleep(cfg.poll_interval);
        }
        
        log_msg("Daemon stopped");
    }
    else if (strcmp(argv[1], "status") == 0) {
        int kb_usb = keyboard_attached_usb();
        /* -1 no es "conectado": es que no se pudo mirar */
        printf("Keyboard USB: %s\n",
               kb_usb > 0 ? "Attached" : (kb_usb == 0 ? "Not found" : "Unknown (cannot read USB devices)"));
    }
    else if (strcmp(argv[1], "display-both") == 0) {
        set_display_both();
    }
    else if (strcmp(argv[1], "display-top") == 0) {
        set_display_top();
    }
    else if (strcmp(argv[1], "brightness") == 0) {
        sync_brightness(&cfg);
    }
    else if (strcmp(argv[1], "battery") == 0) {
        if (argc > 2) {
            /* Batería dinámica: aplica a todas las BAT* (BAT0/BAT1 según kernel) */
            DIR *pdir = opendir("/sys/class/power_supply");
            int applied = 0;
            char val[16];
            snprintf(val, sizeof(val), "%d", atoi(argv[2]));
            if (pdir) {
                struct dirent *pe;
                while ((pe = readdir(pdir)) != NULL) {
                    if (strncmp(pe->d_name, "BAT", 3) != 0) continue;
                    char path[512];
                    snprintf(path, sizeof(path),
                             "/sys/class/power_supply/%s/charge_control_end_threshold", pe->d_name);
                    if (sysfs_write(path, val) == 0) applied++;
                }
                closedir(pdir);
            }
            if (applied > 0) {
                log_msg("Battery limit set to %d%% (%d battery devices)", atoi(argv[2]), applied);
            } else {
                log_msg("Failed to set battery limit");
            }
        } else {
            printf("Battery limit: %d%%\n", cfg.battery_limit);
        }
    }
    else if (strcmp(argv[1], "help") == 0) {
        print_usage(argv[0]);
    }
    else {
        fprintf(stderr, "Unknown command: %s\n", argv[1]);
        print_usage(argv[0]);
        return 1;
    }
    
    return 0;
}
