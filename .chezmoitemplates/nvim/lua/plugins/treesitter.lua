return {
    "nvim-treesitter/nvim-treesitter",
    branch = "main",
    lazy = false,
    config = function(plugin)
        vim.opt.rtp:prepend(plugin.dir .. "/runtime")
        require("config.treesitter").setup()
    end,
}
