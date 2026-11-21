(function () {
    window.createSavedServicesController = function (supabaseClient, userId) {
        const savedIds = new Set();

        return {
            async load() {
                const { data, error } = await supabaseClient
                    .from("saved_services")
                    .select("service_id")
                    .eq("user_id", userId)
                    .order("created_at", { ascending: false });

                if (error) throw error;

                savedIds.clear();
                (data || []).forEach(item => savedIds.add(item.service_id));
            },

            has(serviceId) {
                return savedIds.has(serviceId);
            },

            getIds() {
                return [...savedIds];
            },

            async save(serviceId) {
                if (savedIds.has(serviceId)) return false;

                const { error } = await supabaseClient
                    .from("saved_services")
                    .insert({ user_id: userId, service_id: serviceId });

                if (error && error.code === "23505") {
                    savedIds.add(serviceId);
                    return false;
                }
                if (error) throw error;
                savedIds.add(serviceId);
                return true;
            },

            async remove(serviceId) {
                const { error } = await supabaseClient
                    .from("saved_services")
                    .delete()
                    .eq("user_id", userId)
                    .eq("service_id", serviceId);

                if (error) throw error;
                savedIds.delete(serviceId);
            }
        };
    };
})();
