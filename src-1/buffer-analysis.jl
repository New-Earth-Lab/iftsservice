close(io_img)
close(io_opd)

##
using Mmap


N_buf_size = typemax(UInt16)+1
img_buf_fname = "/mnt/datadrive/DATA/IFTS/mmap-img-buf.bin"
img_buf_times_fname = "/mnt/datadrive/DATA/IFTS/mmap-img-times-buf.bin"
opd_buf_fname = "/mnt/datadrive/DATA/IFTS/mmap-opd-buf.bin"
opd_buf_times_fname = "/mnt/datadrive/DATA/IFTS/mmap-opd-times-buf.bin"

   
io_img = open(img_buf_fname, "r");
io_img_times = open(img_buf_times_fname, "r");
io_opd = open(opd_buf_fname, "r");
io_opd_times = open(opd_buf_times_fname, "r");


# size_img = (384, 340)
size_img = (256,200)

img_vec = mmap(io_img, Vector{Int16}, size_img[1]*size_img[2]*N_buf_size);
img = reshape(img_vec, size_img[1], size_img[2], Int(N_buf_size))
img_times = mmap(io_img_times, Vector{UInt64}, N_buf_size)

opd = mmap(io_opd, Vector{Int64}, N_buf_size)
opd_times = mmap(io_opd_times, Vector{UInt64}, N_buf_size)


## Compensate for the camera bias badness

using AstroImages
imview(img[:,:,3000],clims=Percent(90))

##
using Plots

p1 = plot(opd,xlabel="index", ylabel="OPD (angstroms)")
p2 = plot(opd_times, xlabel="index", ylabel="time (ns)",label="OPD measurement")
# plot!(p2, img_times[img_times.>0],label="image received")

plot!(p2, img_times,label="image received")
plot(p1,p2,layout=(2,1))
##
