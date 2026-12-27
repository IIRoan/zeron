#define _GNU_SOURCE
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <unistd.h>
#include <sys/wait.h>
#include <sys/mman.h>
static double now(){struct timespec t;clock_gettime(CLOCK_MONOTONIC,&t);return t.tv_sec+t.tv_nsec/1e9;}
static volatile unsigned long sink;
static void chunk(){unsigned long x=sink+1;for(int i=0;i<200000;i++)x=x*6364136223846793005UL+1442695040888963407UL;sink=x;}
static int cmp(const void*a,const void*b){double d=*(double*)a-*(double*)b;return d<0?-1:d>0;}
int main(int c,char**v){double secs=atof(v[2]);int n=c>3?atoi(v[3]):1;double end=now()+secs;
 if(!strcmp(v[1],"spin")){int p[2];pipe(p);for(int i=0;i<n;i++)if(!fork()){long k=0;while(now()<end){chunk();k++;}write(p[1],&k,sizeof k);_exit(0);}
  long s=0,k;for(int i=0;i<n;i++){read(p[0],&k,sizeof k);s+=k;}while(wait(0)>0);printf("%.0f chunks/s\n",s/secs);}
 else if(!strcmp(v[1],"lat")){/* wake every 10 ms, touch memory, do a little work, as an event loop does */
  size_t mb=n,len=mb<<20;char*m=mb?mmap(0,len,3,MAP_PRIVATE|MAP_ANONYMOUS,-1,0):0;if(m)for(size_t i=0;i<len;i+=4096)m[i]=i*7+1;
  double*d=malloc(sizeof(double)*200000);int k=0;size_t at=0;
  while(now()<end){double due=now()+.010;struct timespec t={0,10000000};nanosleep(&t,0);
   if(m)for(int i=0;i<256;i++){m[at]++;at=(at+4096)%len;}
   chunk();d[k++]=(now()-due)*1000;}
  qsort(d,k,sizeof*d,cmp);printf("p50 %.2f  p95 %.2f  p99 %.2f  max %.1f ms (%d)\n",d[k/2],d[k*95/100],d[k*99/100],d[k-1],k);}
 else if(!strcmp(v[1],"mem")){size_t len=(size_t)n<<20;char*m=mmap(0,len,3,MAP_PRIVATE|MAP_ANONYMOUS,-1,0);unsigned r=1;long k=0;for(size_t i=0;i<len;i+=8){r=r*1103515245+12345;*(unsigned*)(m+i)=r;}
  while(now()<end)for(size_t i=0;i<len&&now()<end;i+=4096){m[i]++;if(++k%256==0)usleep(4000);}printf("%.0f MB/s touched\n",k/256/secs);}
}
