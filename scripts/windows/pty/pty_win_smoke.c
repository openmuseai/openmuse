/*
 * Smoke test for the patched flutter_pty Windows command/environment builders.
 *
 * It includes the plugin translation unit the same way src/flutter_pty.c does,
 * then drives build_command/build_environment directly and spawns a real child
 * through CreateProcessW - exactly the call that failed with "Failed to create
 * process" in the app.
 *
 * Build (from this directory):
 *   cl /nologo /I..\vendors\flutter_pty\src /I..\vendors\flutter_pty\src\include ^
 *      pty_win_smoke.c /Fe:%TEMP%\pty_win_smoke.exe
 */
#include <stdio.h>
#include <Windows.h>

#include "include/dart_api_dl.c"
#include "flutter_pty_win.c"

int main(void)
{
    const char *executable = "C:\\Windows\\System32\\cmd.exe";
    const char *probe = "C:\\Windows\\System32\\cmd.exe";
    char *arguments[] = {
        (char *)probe,
        "/c",
        "echo pty-smoke-ok> %TEMP%\\pty_smoke_out.txt",
        "arg with spaces",
        "trailing\\",
        NULL};
    char *environment[] = {
        "PATH=C:\\Windows\\System32;C:\\Windows",
        "SMOKE_VAR=value with spaces",
        NULL};

    LPWSTR command = build_command((char *)executable, arguments);
    LPWSTR env_block = build_environment(environment);
    LPWSTR work_dir = build_working_directory("C:\\Windows");

    if (command == NULL || env_block == NULL || work_dir == NULL)
    {
        printf("FAIL: builder returned NULL (command=%p env=%p dir=%p)\n",
               (void *)command, (void *)env_block, (void *)work_dir);
        return 1;
    }

    wprintf(L"command = %ls\n", command);

    int entries = 0;
    LPWSTR cursor = env_block;

    while (*cursor != 0)
    {
        wprintf(L"env[%d]  = %ls\n", entries, cursor);
        cursor += wcslen(cursor) + 1;
        entries++;
    }

    if (entries != 2)
    {
        printf("FAIL: environment block has %d entries, expected 2\n", entries);
        return 1;
    }

    STARTUPINFOW startup;
    PROCESS_INFORMATION process;
    ZeroMemory(&startup, sizeof(startup));
    startup.cb = sizeof(startup);
    ZeroMemory(&process, sizeof(process));

    BOOL ok = CreateProcessW(NULL,
                             command,
                             NULL,
                             NULL,
                             FALSE,
                             CREATE_UNICODE_ENVIRONMENT,
                             env_block,
                             work_dir,
                             &startup,
                             &process);

    if (!ok)
    {
        printf("FAIL: CreateProcessW error=%lu\n", GetLastError());
        return 1;
    }

    WaitForSingleObject(process.hProcess, 10000);
    CloseHandle(process.hProcess);
    CloseHandle(process.hThread);

    printf("PASS: child created (pid=%lu), %d environment entries\n",
           process.dwProcessId, entries);
    return 0;
}
