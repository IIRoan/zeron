/* a check: grows to N MB, works on it for S seconds of its own CPU, exits 0 */
#define _GNU_SOURCE
#include <stdio.h>
#include <stdlib.h>
#include <time.h>
#include <sys/mman.h>
int main(int c,char**v){size_t len=(size_t)atoi(v[1])<<20;double want=atof(v[2]);char*m=mmap(0,len,3,MAP_PRIVATE|MAP_ANONYMOUS,-1,0);unsigned r=1;
 struct timespec t;for(size_t i=0;i<len;i+=8){r=r*1103515245+12345;*(unsigned*)(m+i)=r;}
 unsigned long s=0;do{for(size_t i=0;i<len;i+=4096)s+=++m[i];for(int i=0;i<3000000;i++)s=s*31+i;clock_gettime(CLOCK_PROCESS_CPUTIME_ID,&t);}while(t.tv_sec+t.tv_nsec/1e9<want);
 return s==42;}
