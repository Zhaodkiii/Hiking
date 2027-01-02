import bpy
def preview(sh):
    sh.color_type='MATERIAL';sh.light='STUDIO'
    sh.studio_light='paint.sl';sh.show_specular_highlight=False
    sh.show_cavity=True;sh.cavity_type='SCREEN';sh.curvature_ridge_factor=.42;sh.curvature_valley_factor=.67
    sh.background_type='VIEWPORT';sh.background_color=(.235,.26,.28)
def tune(s):
    for m in bpy.data.materials:
        if m.use_nodes:
            m.diffuse_color=(*(min(1,c**.83) for c in m.diffuse_color[:3]),1)
    preview(s.display.shading)
    for screen in bpy.data.screens:
        for area in screen.areas:
            if area.type=='VIEW_3D' and area.spaces.active.shading.type=='SOLID':
                preview(area.spaces.active.shading)
