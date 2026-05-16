# Motor
- Lenguaje: Zig
- API Gráfica: Raylib (Backend: OpenGL 3.3)

# Editor
- Interfaz: Utiliza el diseño creado con pencil.dev (Implementado vía zgui/ImGui en puente con rlImGui y Docking para un aspecto 1:1).
- Viewport: Panel al centro (Utiliza renderizado a textura / Framebuffer para mostrar la escena 3D).
- Proyectos: Crea proyectos como carpetas individuales las cuales corresponden a un juego completo (estilo Godot).
- Escenas: El guardado y carga de la jerarquía se maneja mediante archivos `.json` (Integrado con la serialización de zflecs).

# Bibliotecas (Tech Stack)
- Raylib (Ventanas, entrada y renderizado)
- zjobs (Multihilo)
- zflecs (Lógica ECS)
- zmath (Matemáticas SIMD)
- zgui + rlImGui (Interfaz del editor)
- zstbi (Carga de imágenes)
- zmesh (Carga de modelos 3D)
- zphysics (Colisiones y gravedad)
- zaudio + steam audio (Sonido espacial)
- zig-steamworks (API de Steam)
- ztracy (Análisis de rendimiento)