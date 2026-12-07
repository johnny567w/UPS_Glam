-- UPSGlam · migración 003: los 3 filtros adicionales (perrito, modo batalla y Don Bosco / identidad UPS).
-- Ejecutar en: Dashboard > SQL Editor. Idempotente: si ya existen, actualiza descripción y parámetros.

insert into public.filters (name, display_name, description, classification, params_schema) values
 ('perrito', 'Perrito',
  'Orejas, nariz y lengua de perrito sobre cada cara detectada',
  'composición',
  '[{"name":"escala","type":"float","default":1.0,"min":0.6,"max":1.6}]'),
 ('batalla', 'Modo Batalla',
  'Tu foto como pantalla de videojuego: colores intensos, mira en tu cara y ¡HEADSHOT!',
  'transformación de color + composición',
  '[{"name":"intensidad","type":"float","default":0.7,"min":0.0,"max":1.0}]'),
 ('don_bosco', 'Don Bosco',
  'Tu cara en el bebé que carga Don Bosco (identidad UPS)',
  'composición (identidad UPS)',
  '[{"name":"escena","type":"int","default":1,"min":1,"max":2},{"name":"tono","type":"float","default":0.7,"min":0.0,"max":1.0}]')
on conflict (name) do update set
  display_name   = excluded.display_name,
  description    = excluded.description,
  classification = excluded.classification,
  params_schema  = excluded.params_schema,
  enabled        = true;
