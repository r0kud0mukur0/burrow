ALTER TABLE project_map_nodes DROP CONSTRAINT project_map_nodes_kind_check;
ALTER TABLE project_map_nodes ADD CONSTRAINT project_map_nodes_kind_check CHECK(kind IN ('core','feature','file','server','service','database','edge','repository','external'));
ALTER TABLE project_map_edges DROP CONSTRAINT project_map_edges_kind_check;
ALTER TABLE project_map_edges ADD CONSTRAINT project_map_edges_kind_check CHECK(kind IN ('contains','implements','depends_on','tests','calls','routes_to','runs_on','deploys_to','stores_in'));
