using Plots
using FINUFFT
using FFTW
using AstroImages
using Statistics



## #################################################################### ##
# Do with real data!

##
using Mmap

timestamp ="2023-10-12T17:10:46.735"

img_buf_fname = "/mnt/datadrive/DATA/IFTS/out-img-$timestamp.bin"
img_buf_times_fname = "/mnt/datadrive/DATA/IFTS/out-img-times-$timestamp.bin"
opd_buf_fname = "/mnt/datadrive/DATA/IFTS/out-opd-$timestamp.bin"
opd_buf_times_fname = "/mnt/datadrive/DATA/IFTS/out-opd-times-$timestamp.bin"

   
io_img = open(img_buf_fname, "r");
io_img_times = open(img_buf_times_fname, "r");
io_opd = open(opd_buf_fname, "r");
io_opd_times = open(opd_buf_times_fname, "r");


# size_img = (384, 340)
size_img = (256,200)


img_times = collect(mmap(io_img_times, Vector{UInt64}))
N_buf_size = length(img_times)
img_vec = mmap(io_img, Vector{Int16})#, size_img[1]*size_img[2]*N_buf_size);
img = collect(reshape(img_vec, size_img[1], size_img[2], Int(N_buf_size)))

opd_angstrom = collect(mmap(io_opd, Vector{Int64}))
opd_times = collect(mmap(io_opd_times, Vector{UInt64}))

using AstroImages

# dark = parent(load("/mnt/datadrive/DATA/CRED2-IFTS/dark.fits"))
# img = Float32.(img) .- dark

close(io_img)
close(io_img_times)
close(io_opd)
close(io_opd_times)

##
using Statistics
dark = median(parent(img)[1:50,1:50,:],dims=(1,2))[:]
##
ts = mean(img[170:210,140:170,:],dims=(1,2))[:]
dark .-= mean(dark)
bias = mean(ts[begin:100])
ts .-= bias .- dark
plot(opd_angstrom, ts)

##

# max_opd_trunc = min(abs(minimum(opd)),maximum(opd))
max_opd_trunc = 5000000
# direction check
# if opd_angstrom[end÷2] < opd_angstrom[end÷2+1] # forwards
#     mask = findfirst(-max_opd_trunc .< opd_angstrom)+100:findlast(opd_angstrom .< max_opd_trunc)-100
# else # backwards
#     mask = findfirst(max_opd_trunc .> opd_angstrom):findlast(-max_opd_trunc .< opd_angstrom)
# end
mask = (:)
using DSP
# tsw = ComplexF32.(view(ts, mask) .* Windows.hamming(length(view(ts, mask))))
tsw = ComplexF32.(view(ts, mask))


opd_m = opd_angstrom .* 1e-10
y = tsw

# f̃_of_𝑓 = fft(y)
𝑓 = fftfreq(length(y), 1/median(diff(opd_m)))
sₖ = collect(𝑓)



# Upsample by asking for more frequencies out
# sₖ_2 = collect(   first(sₖ) : diff(sₖ)[1] : sₖ[end÷2]  )
sₖ_2 = collect(1/2e-6 : 1/1000e-9 - 1/1000.5e-9 : 1/600e-9 )
f̃ₖ_2 = nufft1d3(
    collect(2π .* opd_m[mask]), # xⱼ
    ComplexF64.(collect(y .+ 0im)), # cⱼ
    +1,
    1e-6,
    sₖ_2
)

# ax4 = Axis(fig[4,1],xlabel="wavenumber (1/m)", ylabel="f̃ₖ²", title="NUFFT Upsample")
# lines!(ax4, sₖ_2, abs2.(f̃ₖ_2)[:])




# Now change to wavelength axis.
wavelength_m = 1 ./ sₖ_2
mask = 600e-9 .< wavelength_m .< 2e-6
mask[begin] =false
# Preserve power spectal density as we change bandwidth
# TODO: this is offset by half a bin, not quite correct
dλ_dν = [0; abs.(diff(wavelength_m[mask]) ./ diff(sₖ_2[mask]))]
spec = abs2.(f̃ₖ_2[mask])[:] .* dλ_dν
spec ./= maximum(isfinite, spec)
plot(;size=(800,400),framestyle=:box,xlabel="wavelength (m)", ylabel="power (arb)",margin=10Plots.mm)
plot!(wavelength_m[mask], spec, marker=(1,:circle))#, yscale=:log10)
ylims!(maximum(spec) .* (1e-8, 1.5))

## ########################################## ##
# Cube processing

# sₖ_2 = collect(   first(sₖ) : diff(sₖ)[1]/1 : sₖ[end÷2]  )
sₖ_2 = collect(1/2e-6 : 1/1000e-9 - 1/1000.5e-9 : 1/600e-9 )

img_prepared = img .- reshape(dark,1,1,:) .- bias

# Ys = hcat([y for _ in 1:51200]...)
Ys = reshape(permutedims(img_prepared, (3, 1, 2)), :, size(img_prepared,1)*size(img_prepared,2))
f̃ₖ_2 = @time (nufft1d3(
    collect(2π .* opd_m), # xⱼ
    # ComplexF64.(collect(y .+ 0im)), # cⱼ
    ComplexF64.(collect(Ys .+ 0im)), # cⱼ
    +1,
    1e-6,
    sₖ_2,
    nthreads=32
));


# @time f̃ₖ_2 = nufft1d3(
#     collect(2π .* opd_m), # xⱼ
#     ComplexF64.(collect(y .+ 0im)), # cⱼ
#     +1,
#     1e-6,
#     sₖ_2,
#     nthreads=16
# )

wavelength_m = 1 ./ sₖ_2
mask = 200e-9 .< wavelength_m .< 5000e-9
# Preserve power spectal density as we change bandwidth
# TODO: this is offset by half a bin, not quite correct
dλ_dν = [0; abs.(diff(wavelength_m[mask]) ./ diff(sₖ_2[mask]))]
wavelengths = wavelength_m[mask]
cube = permutedims(
    reshape(abs2.(f̃ₖ_2[mask,:]) .* dλ_dν, :, size(img)[1:2]...), (2,3,1))

save("/mnt/datadrive/DATA/2023-10-12/analysis/cube-out-$timestamp.fits", cube)
save("/mnt/datadrive/DATA/2023-10-12/analysis/wave-out-$timestamp.fits", wavelengths)

