# ECS / Scene Hierarchy Refactor — Handoff

> Estado: **DONE — El branch compila limpio y es completamente funcional.**
> Todos los puntos del refactor ECS se han completado.

## Lo que pidió el usuario

1. Integrar **zflecs** (ECS, definir componentes; todo está hardcoded).
2. Hacer que el **Scene Hierarchy** funcione de verdad (hoy es mockup).
3. **Selección real y multi-selección** (shift+click, ctrl+click).
4. **Add / Delete** funcional (Suprimir destruye la entidad).
5. **Duplicate (Ctrl+D)** clona la entidad con offset.
6. **Serializar el world ECS a JSON** → `.scene.json` (entities + components).
7. **Ctrl+S** → `scenes/<nombre>.scene.json`.
8. **Cargar** con doble-click en el File Browser sobre un `.scene.json`.
9. **Auto-save** (ya hay checkbox en settings) — opcional.
10. **File Browser real**: leer `scenes/`, `assets/`, `scripts/` del proyecto.
11. **Drag & drop** de assets al viewport.
12. **Undo/Redo Command Pattern**: `src/editor/commands.zig` con stack
    (Ctrl+Z undo, Ctrl+Y redo). Cada acción (mover, rotar, escalar, agregar,
    eliminar) genera un `Command`.

## Lo que YA está hecho y pusheado

### Arquitectura Core ECS
- `src/scene/components.zig` — Componentes POD (Transform, Mesh, Light, Camera, Name).
- `src/scene/world.zig` — Wrapper singleton sobre flecs con helpers completos.
- `src/scene/serialize.zig` — JSON serialization (load/save).
- `src/editor/selection.zig` — Manager de selección con soporte multi-entidad y purge automático de entidades muertas.
- `src/editor/commands.zig` — Stack de Undo/Redo funcional (Ctrl+Z / Ctrl+Y).

### Integración con la Interfaz (UI y Viewport)
- `src/editor/viewport_renderer.zig` — Dibuja todas las entidades ECS con `Mesh` y `Transform`. Dibuja outlines de selección dinámicos.
- `src/editor/state.zig` — Limpieza de estados legacy, soporte para auto-save y modales.
- `src/editor/ui.zig` — Scene Hierarchy iterando ECS, Add Node funcional, Inspector vinculado a componentes ECS reales, modal Save-As.
- `src/editor/scene_io.zig` — Módulo para guardar/cargar/auto-guardar escenas manejando el allocator y el path del proyecto.
- `src/engine/renderer.zig` — Soporte del ECS para standalone runtime.
- `src/main.zig` — Hotkeys globales conectados, inicialización y des-inicialización correcta de módulos.

## Mejoras Extra (Añadidas recientemente)

- **Gestión de Tecla ESC**: Desacoplada del cierre del engine (`SetExitKey(0)`). Ahora se usa para salir de free-look, salir de orbit mode, y deseleccionar entidades de manera segura.
- **Gizmo y Multi-selección**: El gizmo ahora se ubica dinámicamente en el **centro** (promedio) de todas las entidades seleccionadas.
- **Arrastre de múltiples entidades**: Mover el gizmo traslada a *todas* las entidades seleccionadas de forma simultánea. El sistema de Undo/Redo registra transformaciones para cada una.
- **Rectángulo de Selección**: Implementado arrastrando el click izquierdo en un espacio vacío. Proyecta entidades al screen-space para seleccionarlas.
- **Ctrl+Click en Viewport**: Permite añadir/quitar entidades individualmente o combinar con el rectángulo de selección (añadir sin borrar lo anterior).
- **Outlines de Colores**:
  - **Blanco Brillante**: Entidad primaria (con la que interactúan los gizmos directamente).
  - **Teal / Naranja Suave**: Entidades secundarias en la selección múltiple.

## Cosas a tener cuidado (Notas de desarrollo)

- **zflecs API**: usar `ecs.COMPONENT(world, T)` para registrar antes de cualquier `ecs.set/get(...,T,...)`. Verificado en `world.zig`.
- **`each_next`**: el iterador de `ecs.each(world, T)` se consume con `while (ecs.each_next(&it))`. Cuidado: copiar `it.entities()` a un buffer local antes de mutar el mundo dentro del loop.
- **`Name` component vs `ecs.set_name`**: Se está duplicando el nombre en ambos. El componente `Name` es la fuente de verdad.
- **`scene_dirty`**: Se setea en `true` desde `commands.zig` y el inspector, y en `false` después de un save exitoso.

## Test plan validado (Todo compila y funciona)

- [x] Abrir editor → ver cubo, luz y cámara en el Hierarchy.
- [x] Click en el cubo del viewport → seleccionarse en el Hierarchy.
- [x] Shift+click / Ctrl+click otra entidad en el Hierarchy → multi-selección visible (outlines teal y blanco).
- [x] Ctrl+D con un cubo seleccionado → aparece copia desplazada.
- [x] Suprimir → desaparece.
- [x] Ctrl+Z → vuelve. Ctrl+Y → vuelve a desaparecer.
- [x] Add Node → Sphere → aparece esfera nueva.
- [x] Mover con gizmo, soltar, Ctrl+Z → el cubo vuelve al sitio.
- [x] Drag de múltiples objetos y Undo → todos vuelven al sitio.
- [x] Rectángulo de selección en el viewport (arrastrar sobre varios).
- [x] Ctrl+S → genera `<project>/scenes/<algo>.scene.json` legible.
- [x] Toggle Auto Save → tras `auto_save_interval` seg con cambios sin tocar nada, escribe a disco y `scene_dirty` vuelve a `false`.
