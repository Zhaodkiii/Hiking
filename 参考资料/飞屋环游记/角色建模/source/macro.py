# Frame the evaluated mesh, including rotations of the neck.
def macro(name,part,caption,frame,width,vec):
    actor=bpy.data.objects[name+'.'+part]
    for ob in sc.objects:
        if ob.type=='MESH' and ob.parent:ob.hide_render=not ob.name.startswith(name+'.')
    sc.frame_set(frame)
    evaluated=actor.evaluated_get(bpy.context.evaluated_depsgraph_get())
    center=evaluated.matrix_world @ (sum((Vector(c) for c in evaluated.bound_box),Vector())*.125)
    if part=='waveHand':
        tips=[p.co for p in evaluated.data.vertices if p.co.z>1.239]
        center=evaluated.matrix_world @ (sum(tips,Vector())/len(tips))
    camera.data.ortho_scale=width
    camera.location=center+Vector(vec)
    camera.rotation_euler=(center-camera.location).to_track_quat('-Z','Y').to_euler()
    sc.render.filepath=str(dest/(caption+'.png'))
    bpy.ops.render.render(write_still=True)
macro('Russell','waveHand','小罗挥手',73,.596,(1.7,-7,.32))
macro('Carl','caneHand','卡尔握杖',45,.435,(.83,-7,2.35))
macro('Russell','cap','小罗帽檐',76,1.02,(3.6,-7,2.19))
macro('Carl','hair','卡尔发流',86,1.088,(-4.78,-7,2.11))
