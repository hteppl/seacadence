// One request per process. The prompt and answer stay on anonymous pipes.
// Exit without printing a partial answer on any model, context or output limit.
#include "llama.h"
#include <algorithm>
#include <iostream>
#include <memory>
#include <string>
#include <vector>

static int edit(const char * path, const std::string & input) {
    auto params = llama_model_default_params();
    params.n_gpu_layers = 99;
    std::unique_ptr<llama_model, decltype(&llama_model_free)> model(
        llama_model_load_from_file(path, params), llama_model_free);
    if (!model) return 2;

    const auto * vocab = llama_model_get_vocab(model.get());
    constexpr int context = 4096;
    std::vector<llama_token> ids(context);
    const int count = llama_tokenize(vocab, input.data(), input.size(), ids.data(), ids.size(), true, true);
    if (count < 1 || count > context - 384) return 3;

    auto cp = llama_context_default_params();
    cp.n_ctx = context;
    cp.n_batch = 512;
    cp.n_threads = 4;
    cp.n_threads_batch = 4;
    std::unique_ptr<llama_context, decltype(&llama_free)> ctx(llama_init_from_model(model.get(), cp), llama_free);
    if (!ctx) return 4;
    std::unique_ptr<llama_batch_ext, decltype(&llama_batch_ext_free)> batch(
        llama_batch_ext_init(ctx.get()), llama_batch_ext_free);
    std::unique_ptr<llama_sampler, decltype(&llama_sampler_free)> sampler(llama_sampler_init_greedy(), llama_sampler_free);
    if (!batch || !sampler) return 5;

    int position = 0;
    auto decode = [&](const llama_token * tokens, int n) {
        llama_batch_ext_clear(batch.get());
        for (int i = 0; i < n; ++i) {
            const int index = llama_batch_ext_add_token(batch.get(), 0, tokens[i]);
            const llama_pos pos = position++;
            if (index < 0 || !llama_batch_ext_set_pos(batch.get(), index, &pos)) return false;
        }
        return llama_batch_ext_set_output_logits(batch.get(), n-1, true)
            && llama_process(ctx.get(), LLAMA_PROCESS_TYPE_DECODE, batch.get()) == 0;
    };
    while (position < count) {
        if (!decode(ids.data() + position, std::min(count - position, int(cp.n_batch)))) return 6;
    }
    std::string result;
    for (int i = 0; i < 1536 && position < context; ++i) {
        const auto token = llama_sampler_sample(sampler.get(), ctx.get(), -1);
        if (llama_vocab_is_eog(vocab, token)) {
            if (result.empty()) return 7;
            std::cout << result;
            return 0;
        }
        char bytes[512];
        const int n = llama_token_to_piece(vocab, token, bytes, sizeof(bytes), 0, false);
        if (n <= 0 || result.size() + n > 24000) return 8;
        result.append(bytes, n);
        if (!decode(&token, 1)) return 9;
    }
    return 10;
}

int main(int argc, char ** argv) {
    if (argc != 2) return 1;
    std::string input(std::istreambuf_iterator<char>(std::cin), {});
    if (input.empty() || input.size() > 32000) return 1;
    llama_log_set([](ggml_log_level, const char *, void *) {}, nullptr);
    llama_backend_init();
    const int code = edit(argv[1], input);
    llama_backend_free();
    return code;
}
