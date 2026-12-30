#include <stdio.h>
#include <string.h>
#include "engine.h"

// Truth table bits 1/2 witness a named status. Bits 4/8 witness an unnamed label.
static const struct { const char *row; unsigned bits; } rows[] = {
    {"StaticText Sent",4}, {"StaticText Not sent",8}, {"StaticText Unsent",0},
    {"StaticText Status Sent",1}, {"StaticText Status Not sent",2},
    {"StaticText Status Pending",0}, {"StaticText Status: Sent",1},
    {"StaticText Delivery Sent",0}, {"Button Sent",0}, {"Link Sent",0},
    {"Button Status Sent",0}, {"TextField Sent",0}, {"StaticText Almost sent",0},
    {"StaticText Sent yesterday",0}, {"StaticText NOT SENT",8},
    {"StaticText Sent!",0}, {"StaticText sEnT",4}
};
int main(void) {
    const char *subjects[]={"status","the label"}, *values[]={"Sent","Not sent"};
    const char *verbs[]={"says","reads","shows"};
    int checks=0;
    const int n=sizeof(rows)/sizeof(rows[0]);
    for(int subject=0;subject<2;subject++) for(int v=0;v<2;v++)
    for(int verb=0;verb<3;verb++) for(int size=0,power=1;size<=3;size++,power*=n)
    for(int code=0;code<power;code++){
        char goal[128], screen[512]="", expected[512]="";
        snprintf(goal,sizeof goal,"Check. Done when %s %s %s.",subjects[subject],verbs[verb],values[v]);
        for(int i=0,x=code;i<size;i++,x/=n){
            int j=x%n;
            char row[128];
            snprintf(row,sizeof row,"#%d %s",i+1,rows[j].row);
            if(i)strcat(screen,"\n");
            strcat(screen,row);
            if(!*expected && (rows[j].bits & (1u<<(subject*2+v))))strcpy(expected,row);
        }
        uint8_t result[512]={0};
        uint64_t len=slip_complete((const uint8_t*)goal,strlen(goal),(const uint8_t*)screen,strlen(screen),result,sizeof result);
        if(blood_last_trap_code()||len!=strlen(expected)||memcmp(result,expected,len)){
            fprintf(stderr,"%s\n%s\nExpected [%s], got [%.*s]\n",goal,screen,expected,(int)sizeof result,result);
            return 1;
        }
        checks++;
    }
    printf("%d checks passed on the compiled Blood completion function\n",checks);
}
