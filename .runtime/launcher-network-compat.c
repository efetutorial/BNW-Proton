#define UNICODE
#define _UNICODE
#include <windows.h>
#include <tlhelp32.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>
#include <stdlib.h>
struct Address {uintptr_t rva;const char *original;const char *replacement;SIZE_T length;};
#include "compat-addresses.h"
/* Resolve exact public URL strings from the installed PE's read-only data.
 * Validate all four before changing any bytes; offsets change on updates. */
static BOOL resolve_addresses(uintptr_t *resolved) {
 const wchar_t *path=L"C:\\users\\steamuser\\AppData\\Local\\Baso Network\\basonw.exe";
 FILE *file=_wfopen(path,L"rb");
 if(!file)return FALSE;
 if(fseek(file,0,SEEK_END)){fclose(file);return FALSE;}
 long size=ftell(file);
 if(size<(long)sizeof(IMAGE_DOS_HEADER)||size>256*1024*1024){fclose(file);return FALSE;}
 unsigned char *data=malloc((size_t)size);
 if(!data){fclose(file);return FALSE;}
 rewind(file);
 BOOL valid=FALSE;
 if(fread(data,1,(size_t)size,file)!=(size_t)size)goto done;
 IMAGE_DOS_HEADER *dos=(void*)data;
 if(dos->e_magic!=IMAGE_DOS_SIGNATURE||dos->e_lfanew<0||(size_t)dos->e_lfanew+sizeof(IMAGE_NT_HEADERS64)>(size_t)size)goto done;
 IMAGE_NT_HEADERS64 *nt=(void*)(data+dos->e_lfanew);
 if(nt->Signature!=IMAGE_NT_SIGNATURE||nt->OptionalHeader.Magic!=IMAGE_NT_OPTIONAL_HDR64_MAGIC)goto done;
 IMAGE_SECTION_HEADER *sections=IMAGE_FIRST_SECTION(nt);
 if((unsigned char*)(sections+nt->FileHeader.NumberOfSections)>data+size)goto done;
 for(size_t i=0;i<sizeof(addresses)/sizeof(addresses[0]);i++){
  const struct Address *a=&addresses[i];unsigned matches=0;
  if(strlen(a->original)!=a->length||strlen(a->replacement)!=a->length)goto done;
  for(unsigned j=0;j<nt->FileHeader.NumberOfSections;j++){
   IMAGE_SECTION_HEADER *s=&sections[j];
   if(memcmp(s->Name,".rdata",6))continue;
   if((size_t)s->PointerToRawData+s->SizeOfRawData>(size_t)size)goto done;
   for(size_t off=0;off+a->length<=s->SizeOfRawData;off++){
    if(!memcmp(data+s->PointerToRawData+off,a->original,a->length)){
     resolved[i]=(uintptr_t)s->VirtualAddress+off;matches++;
    }
   }
  }
  if(matches!=1)goto done;
 }
 valid=TRUE;
done:
 free(data);fclose(file);return valid;
}
int main(void){
 uintptr_t resolved[sizeof(addresses)/sizeof(addresses[0])];
 if(!resolve_addresses(resolved)){
  fputs("Public download URL validation failed; launcher not started\n",stderr);return 9;
 }
 STARTUPINFOW startup={.cb=sizeof(startup)};
 PROCESS_INFORMATION child={0};
 startup.dwFlags=STARTF_USESTDHANDLES;
 startup.hStdInput=GetStdHandle(STD_INPUT_HANDLE);
 startup.hStdOutput=GetStdHandle(STD_OUTPUT_HANDLE);
 startup.hStdError=GetStdHandle(STD_ERROR_HANDLE);
 WCHAR command[]=L"\"C:\\users\\steamuser\\AppData\\Local\\Baso Network\\basonw.exe\"";
 if(!CreateProcessW(L"C:\\users\\steamuser\\AppData\\Local\\Baso Network\\basonw.exe",command,NULL,NULL,TRUE,0,NULL,L"C:\\users\\steamuser\\AppData\\Local\\Baso Network",&startup,&child)){
  fprintf(stderr,"Original launcher could not start: %lu\n",GetLastError());return 8;
 }
 CloseHandle(child.hThread);
 for(int attempt=0;attempt<120;attempt++){
  HANDLE snap=CreateToolhelp32Snapshot(TH32CS_SNAPPROCESS,0);
  PROCESSENTRY32W p={.dwSize=sizeof(p)};DWORD pid=0;
  if(Process32FirstW(snap,&p))do{if(p.th32ProcessID==child.dwProcessId&&!_wcsicmp(p.szExeFile,L"basonw.exe")){pid=p.th32ProcessID;break;}}while(Process32NextW(snap,&p));
  CloseHandle(snap);
  if(!pid){Sleep(250);continue;}
  snap=CreateToolhelp32Snapshot(TH32CS_SNAPMODULE|TH32CS_SNAPMODULE32,pid);
  MODULEENTRY32W m={.dwSize=sizeof(m)};uintptr_t base=0;
  if(Module32FirstW(snap,&m))do{if(!_wcsicmp(m.szModule,L"basonw.exe")){base=(uintptr_t)m.modBaseAddr;break;}}while(Module32NextW(snap,&m));
  CloseHandle(snap);
  if(!base){Sleep(250);continue;}
  HANDLE process=OpenProcess(PROCESS_QUERY_INFORMATION|PROCESS_VM_READ|PROCESS_VM_WRITE|PROCESS_VM_OPERATION,FALSE,pid);
  if(!process){fprintf(stderr,"Launcher access failed: %lu\n",GetLastError());return 2;}
  for(size_t i=0;i<sizeof(addresses)/sizeof(addresses[0]);i++){
   const struct Address *a=&addresses[i];void *at=(void*)(base+resolved[i]);char data[128];SIZE_T got;DWORD old;
   if(a->length>sizeof(data)||!ReadProcessMemory(process,at,data,a->length,&got)||got!=a->length){fprintf(stderr,"Read failed: %lu\n",GetLastError());CloseHandle(process);return 3;}
   if(!memcmp(data,a->replacement,a->length))continue;
   if(memcmp(data,a->original,a->length)){fprintf(stderr,"Unexpected launcher layout; no further changes\n");CloseHandle(process);return 4;}
   if(!VirtualProtectEx(process,at,a->length,PAGE_READWRITE,&old)){fprintf(stderr,"Protection update failed: %lu\n",GetLastError());CloseHandle(process);return 5;}
   BOOL ok=WriteProcessMemory(process,at,a->replacement,a->length,&got);DWORD ignored;
   VirtualProtectEx(process,at,a->length,old,&ignored);
   if(!ok||got!=a->length){fprintf(stderr,"Address update failed: %lu\n",GetLastError());CloseHandle(process);return 6;}
  }
  CloseHandle(process);puts("Public download compatibility configured; launcher file unchanged.");fflush(stdout);
  WaitForSingleObject(child.hProcess,INFINITE);DWORD result=0;GetExitCodeProcess(child.hProcess,&result);CloseHandle(child.hProcess);return (int)result;
 }
 fputs("Launcher did not appear in time\n",stderr);return 7;
}
