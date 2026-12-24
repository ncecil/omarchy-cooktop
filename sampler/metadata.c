// Narrow read-only adapters for local session metadata. No SQL from the UI.
#include <sqlite3.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>

// Extract only a literal unit from a systemd-run invocation. Never return the
// command text, command output, or messages through the FFI.
static void unit(sqlite3_context *ctx, int argc, sqlite3_value **argv) {
    (void)argc;
    const char *s = (const char *)sqlite3_value_text(argv[0]);
    if (!s) return;
    const char *p = strstr(s, "systemd-run ");
    if (!p || (p != s && !strchr(" /\t\n'\";&|",p[-1]))) return;
    p += strlen("systemd-run ");
    const char *end = p + strcspn(p, "\n;&|");
    const char *opt = strstr(p, "--unit");
    if (!opt || opt >= end || opt-p > 256 || (opt != p && opt[-1] != ' ')) return;
    if (opt[6] != '=' && opt[6] != ' ') return;
    p = opt+7;
    size_t n = strspn(p,"abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_.@-");
    if (!n || n > 200 || (p[n] && !strchr(" \t\n'\";",p[n]))) return;
    if (n>8 && !memcmp(p+n-8,".service",8)) n -= 8;
    sqlite3_result_text(ctx,p,(int)n,SQLITE_TRANSIENT);
}

static const char *const queries[] = {
    "SELECT json_array(id,substr(coalesce(name,''),1,96),cwd,cast(updated_at as text)) "
    "FROM threads WHERE archived=0 AND source NOT LIKE '%subagent%' ORDER BY updated_at DESC LIMIT 128",
    "SELECT json_array(thread_id,identity_key) FROM thread_attachments "
    "WHERE attachment_type='worktree' ORDER BY created_at DESC LIMIT 512",
    "SELECT DISTINCT json_array(coalesce(json_extract(item_json,'$.cwd'),''),"
    "coalesce(cook_unit(json_extract(item_json,'$.command')),'')) FROM "
    "(SELECT item_type,item_json,created_at_ms FROM thread_items WHERE thread_id=?1 "
    "ORDER BY rollout_ordinal DESC LIMIT 80) WHERE item_type='commandExecution' "
    "AND created_at_ms >= 1000*(unixepoch()-1800) AND length(cast(item_json AS blob)) < 131072",
    "SELECT json_array(composerId,substr(coalesce(json_extract(value,'$.name'),''),1,96),"
    "coalesce(json_extract(value,'$.agentLocation.worktreePath'),json_extract(value,'$.workspaceIdentifier.uri.fsPath'),''),"
    "coalesce(json_extract(value,'$.agentLocation.type'),''),cast(recency/1000 as text)) "
    "FROM composerHeaders WHERE isArchived=0 AND isSubagent=0 "
    "ORDER BY recency DESC LIMIT 128"
};

static int stop(void *v) { return --*(int *)v <= 0; }

uint64_t cook_query(const char *path, size_t len, uint64_t kind, const char *id,
                    size_t idlen, uint8_t *out, size_t cap) {
    if (!len || len>=4096 || path[0]!='/' || memchr(path,0,len) ||
        kind>=sizeof queries/sizeof *queries || idlen>64) return 0;
    char file[4096];
    memcpy(file,path,len);
    file[len]=0;
    struct stat st;
    if (lstat(file,&st) || !S_ISREG(st.st_mode) || st.st_uid!=getuid()) return 0;
    sqlite3 *db = NULL;
    sqlite3_stmt *q = NULL;
    size_t used=0;
    int budget=200;
    if (sqlite3_open_v2(file,&db,SQLITE_OPEN_READONLY|SQLITE_OPEN_NOFOLLOW,NULL)!=SQLITE_OK) goto done;
    sqlite3_db_config(db,SQLITE_DBCONFIG_TRUSTED_SCHEMA,0,NULL);
    sqlite3_progress_handler(db,1000,stop,&budget);
    sqlite3_limit(db,SQLITE_LIMIT_LENGTH,4*1024*1024);
    sqlite3_create_function(db,"cook_unit",1,SQLITE_UTF8|SQLITE_DIRECTONLY,NULL,unit,NULL,NULL);
    if (sqlite3_prepare_v2(db,queries[kind],-1,&q,NULL)!=SQLITE_OK) goto done;
    if (kind==2) sqlite3_bind_text(q,1,id,(int)idlen,SQLITE_STATIC);
    while (sqlite3_step(q)==SQLITE_ROW) {
        const unsigned char *value=sqlite3_column_text(q,0);
        int n=sqlite3_column_bytes(q,0);
        if (!value || n<=0 || n>4096) continue;
        if ((size_t)n>=cap-used) break;
        memcpy(out+used,value,n);
        used+=n;
        out[used++]='\n';
    }
done:
    sqlite3_finalize(q);
    sqlite3_close(db);
    return used;
}

// Inspect only session ID markers. Never forward a process environment.
uint64_t cook_marker(uint64_t pid, uint8_t *out, size_t cap) {
    static const char *keys[]={"CODEX_THREAD_ID=","CLAUDE_CODE_SESSION_ID=","CURSOR_CONVERSATION_ID="};
    if (cap<37) return 0;
    char path[64], data[32768];
    snprintf(path,sizeof path,"/proc/%llu/environ",(unsigned long long)pid);
    FILE *fp=fopen(path,"re");
    if (!fp) return 0;
    size_t n=fread(data,1,sizeof data,fp);
    fclose(fp);
    for (size_t i=0; i<n;) {
        size_t len=strnlen(data+i,n-i);
        if (i+len>=n) break;
        for (int k=0;k<3;k++) {
            size_t key=strlen(keys[k]);
            if (len==key+36 && !memcmp(data+i,keys[k],key)) {
                out[0]='0'+k;
                memcpy(out+1,data+i+key,36);
                return 37;
            }
        }
        i+=len+1;
    }
    return 0;
}
