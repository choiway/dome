if vim.g.loaded_dome == 1 then
  return
end
vim.g.loaded_dome = 1

require("dome").setup()
