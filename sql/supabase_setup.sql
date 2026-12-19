-- Configuración de Supabase (plan gratuito) para el Vector Store de Memoria CREA
-- 768 dimensiones = tamaño de los vectores de nomic-embed-text (Ollama)
create extension if not exists vector;

create table documents (
  id bigserial primary key,
  content text,
  metadata jsonb,
  embedding vector(768)
);

create function match_documents (
  query_embedding vector(768),
  match_count int default null,
  filter jsonb default '{}'
) returns table (id bigint, content text, metadata jsonb, similarity float)
language plpgsql as $$
#variable_conflict use_column
begin
  return query
  select id, content, metadata, 1 - (documents.embedding <=> query_embedding) as similarity
  from documents
  where metadata @> filter
  order by documents.embedding <=> query_embedding
  limit match_count;
end;
$$;

-- Permisos para la clave service_role que usa n8n
grant all on table public.documents to service_role;
grant usage, select on sequence public.documents_id_seq to service_role;
grant execute on function public.match_documents(vector, int, jsonb) to service_role;

-- Para recargar el historial desde cero (antes de volver a correr la ingesta):
-- delete from documents;
