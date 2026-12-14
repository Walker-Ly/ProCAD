#include "ProCore.h"
#include <assert.h>
#include <math.h>
#include <pthread.h>
#include <stdio.h>
#include <string.h>
_Static_assert(sizeof(PCVertex)==28 && sizeof(PCGuide)==16,"Metal packing");
_Static_assert(sizeof(PCMesh)==40 && sizeof(PCRule)==32,"C array layout");
_Static_assert(sizeof(PCHalfEdge)==16 && sizeof(PCLoop)==40 && sizeof(PCDefinition)==120,"IFC descriptor layout");
static void *exercise(void *unused) {
    (void)unused;
    PCCancel *token=pc_cancel_create();
    PCError error={0};
    PCPoint corners[]={{0,0},{3000,0},{3000,4000}};
    PCTrace takeoff={0};
    assert(pc_trace(corners,3,1,&takeoff,&error));
    assert(takeoff.area==6000000 && takeoff.length==12000);
    assert(!pc_trace(NULL,3,1,&takeoff,&error) && takeoff.area==6000000);
    assert(!pc_trace(corners,257,0,&takeoff,&error));
    assert(!pc_trace(corners,3,1,NULL,&error));
    assert(pc_trace(corners,3,0,&takeoff,&error) && takeoff.length==7000);
    PCFeature box={.id=42,.size={10,8,5},.scale=1};
    PCRequest request={.features=&box,.featureCount=1,.workers=4};
    PCScene *scene=NULL;
    for(int i=0;i<200;++i){
        PCScene *next=pc_evaluate(&request,scene,token,&error);
        assert(next);
        pc_scene_free(scene);
        scene=next;
        PCView view=pc_view(scene);
        assert(view.rebuilt==(i==0) && view.count==1 && view.bytes>0);
        PCBody body=view.bodies[0];
        assert(body.id==42 && body.volume==400 && body.fine.indexCount==36 && body.cornerCount==8);
        assert(body.fine.indices[0]<24 && body.fine.vertices[0].face<6);
        assert(body.faceCount==6 && body.edgeCount==12 && body.planar && body.orthogonal);
        assert(body.faces[0].area==50 && body.edges[0].length>0 && body.corners[0].x==-5);
        uint8_t mask=1;
        PCHit hit;
        PCRay ray={.origin={1,2,20},.direction={0,0,-1},.maxZ=INFINITY};
        assert(pc_pick(scene,ray,&mask,1,&hit) && hit.body==0 && hit.position.z==5);
        assert(!pc_pick(scene,ray,NULL,1,&hit));
        if (i % 10 == 0) {
            PCBytes data = pc_export(scene,0,0.1,&mask,1,&error);
            assert(data.data && data.length==684);
            PCProfile profile=pc_read_prism(data.data,(uint32_t)data.length,0,&error);
            pc_bytes_free(data);
            assert(profile.points && profile.count==4 && profile.height==5.0);
            pc_profile_free(profile);
            PCClashView result=pc_clashes(scene,&mask,1,token,&error);
            assert(result.owner && result.pairCount==0 && result.excludedCount==0);
            pc_clashes_free(result);
            PCDrawing section=pc_project(scene,&mask,1,0,2.5,token,&error);
            assert(section.owner && !section.curved && section.pathCount>=5 && section.pointCount>=12);
            for(uint32_t n=0;n<section.pathCount;++n) {
                PCPath q=section.paths[n];
                assert(q.first+q.count<=section.pointCount && q.kind<=3 && q.body==0);
            }
            pc_project_free(section);
            PCDefinitions original=pc_definitions(scene,&error);
            assert(original.count==1 && original.items);
            PCDefinition def=original.items[0];
            assert(def.kind==0 && def.shellCount==1 && def.vertexCount==8 && def.edgeCount==24 && def.faceCount==6);
            assert(def.faces[1].count==4 && def.edges[def.faces[1].first].start<def.vertexCount);
            pc_definitions_free(original);
            assert(!pc_project(scene,NULL,1,0,2.5,token,&error).owner);
            uint8_t pixels[64*64];
            memset(pixels,255,sizeof pixels);memset(pixels+128,0,64);
            PCScan scan=pc_scan(pixels,64,64,145,&error);
            assert(scan.count==1 && scan.segments && scan.segments[0].bx==64.);
            pc_scan_free(scan);
        }
    }
    box.size.z=-1;
    assert(!pc_evaluate(&request,scene,token,&error) && error.node==0 && strlen(error.message)>5);
    assert(pc_view(scene).bodies[0].volume==400);
    box.size.z=1;
    request.featureCount=90000;
    assert(!pc_evaluate(&request,scene,token,&error));
    request.featureCount=1;
    PCPoint levels[]={{0,-5},{0,5},{0,-5},{0,5}};
    PCFeature site={.kind=20,.id=2,.size={100,200,25},.scale=1,.shift={2,2},.parameter=1,.pointCount=4};
    PCRequest terrain={.features=&site,.featureCount=1,.points=levels,.pointCount=4};
    PCScene *land=pc_evaluate(&terrain,NULL,token,&error);
    assert(land);
    PCGrade grade=pc_grade(land,0,1.0,token,&error);
    assert(grade.owner && grade.count>0 && fabs(grade.stats.cut-25000)<1e-6 && fabs(grade.stats.fill-25000)<1e-6);
    pc_grade_free(grade);
    assert(pc_grade(land,1,1.0,token,&error).owner==NULL);
    pc_scene_free(land);
    pc_cancel_request(token);
    assert(!pc_evaluate(&request,scene,token,&error));
    pc_scene_free(scene);
    pc_cancel_free(token);
    return NULL;
}
int main(void) {
    assert(pc_abi_version()==1);
    pthread_t threads[4];
    for(int i=0;i<4;++i) assert(pthread_create(&threads[i],NULL,exercise,NULL)==0);
    for(int i=0;i<4;++i) assert(pthread_join(threads[i],NULL)==0);
    puts("Bridge passed • 800 evaluations on four concurrent callers");
}

